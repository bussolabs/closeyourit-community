# frozen_string_literal: true

module Coworkers
  module Knowledge
    # The lead of a team approves or refuses one memory its squad proposed. A person can still retire it.
    class LeadReview < ApplicationService
      ACTIONS = { "approve_memory" => "approve", "reject_memory" => "reject" }.freeze
      REASON = 500

      def self.brief(turn)
        entry = turn.knowledge_entry
        rules = KnowledgeEntry.current.where(team_id: entry.team_id, project_id: [ nil, entry.project_id ])
                              .order(reviewed_at: :desc).limit(Brief::LIMIT)
        { team: turn.puck.team.name, name: turn.puck.name, instructions: turn.puck.instructions,
          memory: { title: entry.title, body: entry.body, source: entry.source, author: entry.author_name,
                    scope: entry.project_id ? "project" : "team", replaces: entry.previous_id && rules.find { |row| row.id == entry.previous_id }&.body },
          current: rules.map { |row| { title: row.title, body: row.body } } }
      end

      def self.outcome(turn)
        entry = turn.knowledge_entry
        return { action: "review_memory", status: "refused", refusal: "unavailable" } unless entry.reviewer_puck_id == turn.puck_id

        { action: entry.status == "rejected" ? "reject_memory" : "approve_memory", status: "applied", refusal: nil }
      end

      def initialize(turn:, commands:)
        @turn = turn
        @commands = commands
      end

      def call
        command = @commands.first
        return invalid unless @commands.one? && command.is_a?(Hash) && command.keys.sort == %w[action reason] && ACTIONS.key?(command["action"])
        return invalid unless command["reason"].is_a?(String) && command["reason"].strip.length.between?(1, REASON)

        entry = @turn.knowledge_entry
        # A refused decision leaves the memory waiting for a person, so the turn still ends.
        Decide.call(account: @turn.account, organization: @turn.organization, team_id: entry.team_id, project_id: entry.project_id,
                    id: entry.id, version: entry.version, confirmed: true, command: ACTIONS.fetch(command["action"]),
                    lead: @turn.puck, note: command["reason"].strip)
        entry.reload
        Result.ok(entry)
      end

      private

      def invalid
        Result.err(AppError.new("Invalid memory review", code: "R422-COWORKERS-044"))
      end
    end
  end
end
