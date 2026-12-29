# frozen_string_literal: true

module Ticketing
  # CYRA-1474 — what the author of a request just sent reads on its page: the check under way, the questions
  # to answer now, or that nothing is missing. Nil state = nothing to say.
  class Intake
    WINDOW = 1.hour

    def self.recent?(ticket) = ticket.origin == "form" && ticket.created_at > WINDOW.ago

    def self.frame_id(ticket) = "ticket_intake_#{ticket.id}"

    def initialize(ticket:, account:, organization:)
      @ticket = ticket
      @account = account
      @organization = organization
    end

    def state
      return @state if defined?(@state)

      @state = compute_state
    end

    def questions
      @questions ||= @ticket.questions.origin_agent.blocking_open
                            .readable_by(@account, organization: @organization).order(:created_at, :position, :id).to_a
    end

    private

    def compute_state
      return unless mine? && self.class.recent?(@ticket)
      return :questions if questions.any?
      return unless machines_will_look?

      workflow&.triaged_at? ? :clear : :checking
    end

    def mine? = @account.present? && @ticket.created_by_id == @account.id

    def machines_will_look?
      project = @ticket.project
      return false unless project.github_repository && project.auto_go_ahead_enabled? && !project.paused?
      return false if workflow && (workflow.blocked_at? || workflow.cancelled_at? || workflow.completed_at?)

      @ticket.agent_eligibility_allowed? ||
        (@ticket.agent_eligibility_pending? && @ticket.agent_eligibility_advice_unknown?)
    end

    def workflow = @ticket.agent_workflow
  end
end
