# frozen_string_literal: true

module Knowledge
  class CorrectionPatterns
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

    private

    def groups
      @events.preload(ticket: :project).limit(500).group_by do |row|
        [ row.ticket.project_id, row.data.fetch("reason").squish.downcase ]
      end.values
    end
  end
end
