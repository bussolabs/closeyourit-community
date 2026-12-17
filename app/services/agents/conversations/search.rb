# frozen_string_literal: true

module Agents
  module Conversations
    # CYRA-1140 — finds the past attempts whose saved conversation names a text, an error code or a file path.
    # Literal and case-insensitive: codes like LeaseExpired or app/models/x.rb must match as typed. Only the
    # conversations still kept (AttemptConversation.visible) of the tickets the caller passes in, which is
    # where permissions live: callers give the tickets of the projects the reader can see.
    class Search
      MIN_LENGTH = 3
      LIMIT = 50
      CONTEXT = 80

      Hit = Data.define(:attempt, :ticket, :message_index, :role, :snippet)

      def self.call(...) = new(...).call

      def initialize(query:, organization:, tickets:)
        @term = query.to_s.strip
        @organization = organization
        @tickets = tickets
      end

      def call
        return [] if @term.length < MIN_LENGTH

        candidates.filter_map { |conversation| hit(conversation) }
      end

      private

      # The messages are matched on their stored JSON text, so the term is escaped the way JSON stores it.
      def candidates
        pattern = "%#{AttemptConversation.sanitize_sql_like(JSON.generate(@term)[1..-2])}%"
        AttemptConversation.visible
          .joins(attempt: :workflow)
          .where(agents_attempts: { organization_id: @organization.id })
          .where(agents_workflows: { ticket_id: @tickets.select(:id) })
          .where("agents_attempt_conversations.messages::text ILIKE ?", pattern)
          .order(created_at: :desc)
          .limit(LIMIT)
          .preload(attempt: { workflow: { ticket: :project } })
      end

      # The first message that names the term; a match only on the JSON keys (e.g. "role") is not a hit.
      def hit(conversation)
        needle = @term.downcase
        conversation.messages.each_with_index do |message, index|
          text = message["text"].to_s
          position = text.downcase.index(needle)
          next if position.nil?

          attempt = conversation.attempt
          return Hit.new(attempt:, ticket: attempt.workflow.ticket, message_index: index, role: message["role"],
                         snippet: snippet(text, position))
        end
        nil
      end

      def snippet(text, position)
        start = [ position - CONTEXT, 0 ].max
        piece = text[start, @term.length + (CONTEXT * 2)].squish
        piece = "…#{piece}" if start.positive?
        piece = "#{piece}…" if start + @term.length + (CONTEXT * 2) < text.length
        piece
      end
    end
  end
end
