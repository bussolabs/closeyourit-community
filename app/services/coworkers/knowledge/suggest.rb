# frozen_string_literal: true

module Coworkers
  module Knowledge
    class Suggest < Operation
      private

      def perform
        origin = author
        attrs = { title: label(@options[:title], max: 120), source: label(@options[:source], max: 240),
                  body: clean(@options[:body], max: 2000), author_id: @account.id, author_membership_id: @seat.id, **origin }
        id = receipt
        previous_id = @options[:previous_id]
        raise Invalid unless previous_id.nil? || uuid?(previous_id)

        existing = records.find_by(id:)
        if existing
          raise Conflict unless existing.previous_id == previous_id && attrs.all? { |key, value| existing[key] == value }
          return item(existing)
        end

        revision = previous_id ? replacement(previous_id) : { version: 1, topic_id: id }
        duplicates = records.where(status: %w[active pending]).where("lower(title) = lower(?)", attrs[:title])
        raise Conflict if duplicates.where.not(topic_id: revision[:topic_id]).exists?

        entry = records.create!(**attrs, **revision, id:)
        ask_lead(entry)
        item(entry)
      end

      # Without a paired Mac or a lead the proposal waits for a person, as before.
      def ask_lead(entry)
        return if entry.author_puck_id.nil? || entry.external

        lead_id = Rooms::Routing.root_id(@organization, @team.id)
        Turn.open_review(entry, account: @account, puck_id: lead_id) if lead_id
      end

      def label(value, max:)
        value = clean(value, max:)
        raise Invalid if value.match?(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/)

        value
      end

      def replacement(id)
        previous = records.current.lock.find(id)
        raise Conflict unless @options[:expected_version].to_s == previous.version.to_s

        versions = records.where(topic_id: previous.topic_id)
        raise Conflict if versions.exists?(status: "pending")

        { previous_id: id, topic_id: previous.topic_id, version: versions.maximum(:version) + 1 }
      end

      # Internal suggestions from a role stay bound to the single project in its mandate.
      def author
        return delivered(@options[:attempt]) if @options.key?(:attempt)
        return { author_name: @account.name, source_run_id: nil, author_puck_id: nil, external: false } unless @options.key?(:run_id)

        run = authorized_source(@options[:run_id], @account.id)
        { author_name: run.puck.name, source_run_id: run.id, author_puck_id: run.puck_id, external: read_outside?(run) }
      end

      # The Puck read only the project's files, and its tests passed.
      def delivered(attempt)
        raise Denied unless @link && attempt.status == "delivered" && attempt.puck.team_id == @team.id && attempt.task.project_id == @project_id

        { author_name: attempt.puck.name, source_attempt_id: attempt.id, author_puck_id: attempt.puck_id, external: false }
      end

      # Tools return tickets, logs and pages other people wrote, so their use anywhere in the chain counts.
      def read_outside?(run)
        while run
          return true if run.untrusted_thread? || run.tool_calls.exists?

          run = run.parent_run
        end
        false
      end
    end
  end
end
