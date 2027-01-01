# frozen_string_literal: true

module Ticketing
  # The mark a person puts on a ticket: "blocked" keeps it for people (Ticket#people_only?), "allowed" opens it to
  # the agents. The reset takes the mark away and the ticket is allowed again. CYRA-184, CYRA-1512
  class SetAgentEligibility < ApplicationService
    SOURCES = %i[human reset].freeze
    CHOICES = %w[allowed blocked].freeze

    def initialize(ticket:, source:, eligibility: nil, reason: nil, actor: nil, true_actor: nil)
      @ticket = ticket
      @source = source.to_sym
      @eligibility = eligibility.to_s
      @reason = reason
      @actor = actor
      @true_actor = true_actor
    end

    def call
      return invalid_source unless SOURCES.include?(@source)
      return invalid_eligibility if @source == :human && CHOICES.exclude?(@eligibility)

      @ticket.with_lock { write }
      Result.ok(@ticket)
    end

    private

    def write
      # Without a person's mark there is nothing to take away: what the old automatic check wrote counts for nothing.
      return if @source == :reset && @ticket.agent_eligibility_source_automatic?

      from = @ticket.agent_eligibility
      @ticket.assign_attributes(attributes)
      return unless @ticket.changed?

      @ticket.update!(agent_eligibility_decided_at: (Time.current if @source == :human))
      RecordActivity.call(ticket: @ticket, actor: @actor, true_actor: @true_actor, action: "agent_eligibility_overridden",
                          data: { agent_eligibility: { from:, to: @ticket.agent_eligibility },
                                  reason: @ticket.agent_eligibility_reason }.compact)
      ActiveRecord.after_all_transactions_commit { broadcast }
    end

    def attributes
      if @source == :reset
        return { agent_eligibility: :allowed, agent_eligibility_source: :automatic,
                 agent_eligibility_reason: nil, agent_eligibility_decided_by: nil }
      end

      { agent_eligibility: @eligibility, agent_eligibility_source: :human,
        agent_eligibility_reason: @reason, agent_eligibility_decided_by: @actor }
    end

    # The switch stays out of this partial: it belongs to one viewer, and a broadcast does not know who is looking.
    def broadcast
      Turbo::StreamsChannel.broadcast_replace_to(
        Realtime::Streams.ticket(@ticket),
        target: "#{ActionView::RecordIdentifier.dom_id(@ticket)}_agent_eligibility",
        partial: "member/tickets/agent_eligibility",
        locals: { ticket: @ticket }
      )
    end

    def invalid_source
      Result.err(AppError.new("Unknown source of the agent mark", code: "R422-TICKET-012"))
    end

    def invalid_eligibility
      Result.err(AppError.new("The agent mark must be allowed or blocked", code: "R422-TICKET-013"))
    end
  end
end
