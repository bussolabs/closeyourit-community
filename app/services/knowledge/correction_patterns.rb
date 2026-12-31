# frozen_string_literal: true

module Knowledge
  class CorrectionPatterns
    include ::Ingest::PiiScrubbing
    Pattern = Data.define(:event, :tickets)

    def self.events(organization:, tickets:)
      Ticketing::Event.joins(:actor)
        .where(organization:, ticket_id: tickets.select(:id), action: "review_rejected",
               accounts: { kind: Accounts::Account.kinds.fetch("human") }, created_at: 30.days.ago..Time.current)
        .where("true_actor_id IS NULL OR true_actor_id = actor_id")
        .where("btrim(data->>'reason') <> ''").order(created_at: :desc, id: :desc)
    end

    def initialize(events)
      @events = events
    end

    def recent
      groups.first(5).map { |rows| Pattern.new(rows.first, rows.map(&:ticket_id).uniq.size) }
    end

    def for_attempt(ticket)
      groups.filter_map do |rows|
        ids = rows.map(&:ticket_id).uniq
        next unless ids.include?(ticket.id)

        "Human review (#{ids.size} distinct tickets): #{scrub_message(rows.first.data.fetch('reason')).squish.first(500)}"
      end.first(8)
    end

    private

    def groups
      @events.preload(ticket: :project).limit(500).group_by do |row|
        [ row.ticket.project_id, row.data.fetch("reason").squish.downcase ]
      end.values
    end
  end
end
