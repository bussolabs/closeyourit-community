# frozen_string_literal: true

module Agents
  module Candidates
    # Recover only a single explicit request for the delivery still under review. CYRA-1422
    class RecoverRework < ApplicationService
      def initialize(workflow:)
        @workflow = workflow
        @candidate_id = workflow.review_candidate_id
        @verified_at = workflow.candidate_verified_at
      end

      def call
        ApplicationRecord.transaction do
          ticket = Ticketing::Ticket.lock.find(@workflow.ticket_id)
          @workflow.lock!
          return unless waiting? && eligible?(ticket)

          event = request(ticket)
          return unless event
          return unless @workflow.send_phase_back_to_work!("autopilot")

          @workflow.reload.update!(**Agents::Workflow.cleared_block)
          Ticketing::ReviewNote.where(updated_at: ..event.created_at).mark_sent!(ticket:, event:)
          Ticketing::RecordActivity.call(ticket:, action: "review_rework_recovered", actor_name: "CloseYourIt",
                                         data: { rejection_id: event.id, candidate_id: @candidate_id })
        end
      rescue StandardError => e
        Rails.logger.error("Agents::Candidates::RecoverRework: #{@workflow.id} #{e.class}: #{e.message}")
      end

      private

      def waiting?
        @workflow.review_candidate_id == @candidate_id && @workflow.candidate_verified_at == @verified_at &&
          @workflow.autopilot_started_at? && !@workflow.set_aside_at? && !@workflow.blocked_kind? &&
          @workflow.phase == Workflows::RejectedDelivery::PHASE
      end

      def eligible?(ticket)
        ticket.status&.category_in_progress? && !ticket.status.review_gate? &&
          !ticket.agent_eligibility_blocked? && !ticket.blocked?
      end

      def request(ticket)
        candidate = @workflow.review_candidate
        return unless candidate&.verified_at && candidate.workflow_id == @workflow.id

        events = Ticketing::Event.where(ticket:, action: Workflows::RejectedDelivery::ACTION,
                                        created_at: @verified_at..).limit(2).to_a
        event = events.first
        return unless events.one? && event.data["mode"] == "rework" && !event.data["approval_withdrawn"]
        return unless Workflows::RejectedDelivery.rejected?(@workflow)
        return unless unambiguous?(candidate, event)

        event
      end

      def unambiguous?(candidate, event)
        return false if candidate.verified_at > event.created_at || @workflow.autopilot_completed_at > event.created_at
        return false if !event.data.key?("delivery") && [ @verified_at, candidate.verified_at ].include?(event.created_at)
        return false if @workflow.attempts.where(phase: "autopilot").where.not(id: candidate.attempt_id)
                                 .where(started_at: candidate.attempt.started_at..).exists?

        @workflow.delivery_candidates.where.not(id: candidate.id)
                 .where("created_at >= ? OR verified_at >= ?", candidate.verified_at, candidate.verified_at).none?
      end
    end
  end
end
