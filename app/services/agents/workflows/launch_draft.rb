# frozen_string_literal: true

module Agents
  module Workflows
    # Hold an eligible first triage without changing the ticket's eligibility or starting a lease.
    class LaunchDraft < ApplicationService
      LIMIT = 8_000

      def self.available?(ticket)
        workflow = ticket.agent_workflow
        ticket.agent_workable? && !ticket.status.category_done? && workflow&.ready_execution_phase == "triage" &&
          !ticket.project.paused? && ticket.project.github_repository.present? && !workflow.attempts.exists? &&
          (workflow.launch_draft_pending? || (workflow.launch_draft.nil? && queued?(ticket)))
      end

      def self.queued?(ticket)
        TicketQueues::Candidates.new(project: ticket.project, host: nil).relation.exists?(ticket.id)
      end

      def initialize(ticket:, actor:, mode:, revision: nil, prompt: nil, true_actor: nil)
        @true_actor = true_actor
        @ticket, @actor, @mode, @revision = ticket, actor, mode, revision
        # The textarea counts LF, but form submissions use CRLF.
        @prompt = prompt.gsub(/\r\n?/, "\n") if prompt.is_a?(String)
      end

      def call
        Workflow.transaction(requires_new: true) do
          project = @ticket.project.lock!("FOR SHARE")
          @ticket.lock!
          @workflow = @ticket.agent_workflow&.lock!
          next :unavailable unless @ticket.project_id == project.id && @workflow

          TicketQueues::CandidateSnapshot.lock_dependencies(@ticket)
          next :unavailable unless self.class.available?(@ticket)

          @draft = @workflow.launch_draft
          persist
        end || :unavailable
      rescue ActiveRecord::RecordNotFound
        :unavailable
      end

      private

      def persist
        return create if @mode == "create"
        return :stale unless @workflow.launch_draft_pending? && @draft.fetch("revision") == @revision
        return write(initial_text) if @mode == "refresh"
        return :stale unless @draft.fetch("snapshot") == snapshot && @draft.fetch("edited_at") == @workflow.updated_at.iso8601(6)
        return :invalid unless %w[save confirm].include?(@mode) && valid_note?

        write(@prompt.strip, confirmed: @mode == "confirm")
      end

      def create
        return :stale if @draft

        write(initial_text)
      end

      def initial_text
        text = [ @ticket.title, @ticket.description, Ticketing::BodyText.scenarios(@ticket.scenarios),
                 Ticketing::BodyText.conditions(@ticket.conditions) ].compact_blank.join("\n\n").gsub(/\r\n?/, "\n")
        return text if units(text) <= LIMIT

        text.encode("UTF-16LE").byteslice(0, (LIMIT - 1) * 2).encode("UTF-8", invalid: :replace, replace: "") + "…"
      end

      def units(text) = text.encode("UTF-16LE").bytesize / 2

      def valid_note?
        @prompt.is_a?(String) && @prompt.present? && !@prompt.include?("\0") && units(@prompt) <= LIMIT
      end

      def snapshot
        selection = TicketQueues::Selection
        repository = @ticket.project.github_repository
        [ selection.candidate_version(@ticket), selection.repository_fingerprint(repository), @ticket.updated_at.iso8601(6) ]
      end

      def write(text, confirmed: false)
        now = Time.current
        value = { text:, revision: SecureRandom.uuid, snapshot:, edited_at: now.iso8601(6),
                  actor_id: @actor.id, state: confirmed ? "confirmed" : "pending" }
        @workflow.update!(launch_draft: value, updated_at: now)
        # Reapply every queue filter inside this transaction. A failed check restores the pending draft.
        raise ActiveRecord::Rollback if confirmed && !self.class.queued?(@ticket)

        return :saved unless confirmed

        Ticketing::RecordActivity.call(ticket: @ticket, action: "agent_launch_confirmed", actor: @actor,
                                       true_actor: @true_actor, data: { workflow_id: @workflow.id })
        :confirmed
      end
    end
  end
end
