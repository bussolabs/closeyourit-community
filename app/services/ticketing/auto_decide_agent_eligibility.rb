# frozen_string_literal: true

module Ticketing
  # Approval requires current advice and a verified team creator, under the central writer lock.
  # Disabling the switch prevents new approvals but preserves earlier ones. Content changes
  # withdraw automatic approvals regardless of that switch. CYRA-1219.
  class AutoDecideAgentEligibility < ApplicationService
    # CYRA-1458 — what the short route looks at later: money on the finished code (SensitiveChangesGate), missing
    # details at the triage, which asks the reporter. Any other risk still waits for a person here.
    SHORT_ROUTE_RISKS = %w[payments_billing underspecified].freeze

    def initialize(ticket:)
      @ticket = ticket
    end

    def call
      @ticket.with_lock do
        was_allowed = @ticket.agent_eligibility_allowed?
        result = SetAgentEligibility.call(ticket: @ticket, source: :go_ahead)
        if result.ok? && !was_allowed && @ticket.agent_eligibility_allowed?
          Agents::Workflows::ResumeSetAside.call(ticket: @ticket, by_server: true)
        end
        result
      end
    end

    # Called only by the central writer while holding the ticket lock. CYRA-1219.
    def attributes
      return {} unless @ticket.agent_eligibility_source_automatic?
      return decision(:pending, in_reporter_locale { I18n.t("agents.supporter.go_ahead_withdrawn") }) if withdrawable?
      return {} unless awaiting_go_ahead? && decidable?
      return { agent_eligibility_reason: in_reporter_locale { hold_reason } } if needs_a_person?

      decision(:allowed, go_ahead_reason)
    end

    private

    # CYRA-1382 — the server no longer holds the ticket when it sets the work aside: only a ticket held by the
    # set-asides that came before (a closed run) still waits here for the go-ahead.
    def awaiting_go_ahead?
      @ticket.agent_eligibility_pending? ||
        (@ticket.agent_eligibility_blocked? && Agents::Workflows::ExhaustedBudget.closed?(@ticket.agent_workflow))
    end

    def decidable?
      favourable? && !@ticket.agent_eligibility_stale? && switched_on? && from_the_team?
    end

    def favourable? = @ticket.agent_eligibility_advice_allowed? || left_to_the_short_route?

    def left_to_the_short_route?
      return false unless @ticket.agent_eligibility_advice_blocked? && !@ticket.kind_epic?
      return false unless @ticket.project.fast_lane_mode == Agents::Plans::CodeFirst::MODE

      advice_risks.any? && (advice_risks - SHORT_ROUTE_RISKS).empty?
    end

    # The risks live only in the history: the latest advice wrote them there.
    def advice_risks
      @advice_risks ||= Array(Event.where(ticket: @ticket, action: "agent_eligibility_evaluated")
                                   .order(:created_at).last&.data&.fetch("risks", nil))
    end

    def switched_on? = @ticket.project.reload.auto_go_ahead_enabled?

    def from_the_team? = @ticket.team_authored? || Ticketing::Ticket::SYSTEM_ORIGINS.include?(@ticket.origin)

    def withdrawable?
      @ticket.agent_eligibility_allowed? &&
        (@ticket.agent_eligibility_stale? || !favourable? || needs_a_person?)
    end

    def decision(eligibility, reason)
      { agent_eligibility: eligibility, agent_eligibility_reason: reason,
        agent_eligibility_decided_at: Time.current, agent_eligibility_decided_by: nil }
    end

    def needs_a_person?
      reserved_matches.any? || bypass_matches.any?
    end

    def text = AgentEligibilityText.call(ticket: @ticket)

    # CYRA-1454 — only the entries the organization or the project listed. A built-in word («invoice», «password») says
    # what the ticket talks about, not what it changes: the advice read the text, and the plan gate reads the files.
    def reserved_matches
      @reserved_matches ||= Agents::Supporters::ReservedTopics
                            .new(organization: @ticket.project.organization, project: @ticket.project)
                            .match_listed(text:)
    end

    def bypass_matches = @bypass_matches ||= Agents::Supporters::BypassGuard.match(text)

    def go_ahead_reason
      return @ticket.agent_eligibility_advice_reason if @ticket.agent_eligibility_advice_allowed?

      in_reporter_locale { I18n.t("agents.supporter.short_route_go_ahead") }
    end

    def in_reporter_locale(&) = I18n.with_locale(@ticket.reporter&.effective_locale || I18n.default_locale, &)

    def hold_reason
      return I18n.t("agents.supporter.held_for_person.bypass") if reserved_matches.empty?

      I18n.t("agents.supporter.held_for_person.reserved", words: reserved_matches.map(&:value).first(3).join(", "))
    end
  end
end
