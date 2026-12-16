# frozen_string_literal: true

module Ticketing
  module Tidy
    # The open tickets that look forgotten, in five groups, each row with the sentence that says why. A
    # ticket sits in the first group that claims it, in GROUPS order. Every read is in bulk for all the
    # open tickets; nothing here closes anything — the page proposes, a person decides. CYRA-1149
    class Detect < ApplicationService
      DONE_CATEGORY = ::Types::TicketStatus.categories.fetch("done")
      GROUPS = %i[merged agent_done error_gone duplicates stale].freeze

      Entry = Data.define(:ticket, :reason)
      Pair = Data.define(:ticket, :twin, :similarity, :reason)
      # `entries` holds at most Constants::TIDY_GROUP_LIMIT rows; `total` counts them all.
      Group = Data.define(:key, :entries, :total) do
        def empty? = total.zero?
      end
      Report = Data.define(:groups) do
        def total = groups.sum(&:total)
        def empty? = total.zero?
        def group(key) = groups.find { |group| group.key == key }
      end

      NEIGHBOURS_SQL = <<~SQL.squish.freeze
        SELECT a.id, b.id, (a.embedding <=> b.embedding) AS distance
        FROM ticketing_tickets a
        JOIN ticketing_tickets b ON b.project_id = a.project_id AND b.id > a.id
        WHERE a.id IN (:ids) AND b.id IN (:ids) AND (a.embedding <=> b.embedding) <= :max_distance
        ORDER BY distance
      SQL

      def initialize(tickets:, now: Time.current)
        @tickets = tickets
        @now = now
      end

      def call
        open = @tickets.joins(:status).where.not(types_ticket_statuses: { category: DONE_CATEGORY })
        @created = open.pluck(:id, :created_at).to_h
        return Result.ok(Report.new(groups: GROUPS.map { |key| Group.new(key:, entries: [], total: 0) })) if @created.empty?

        taken = Set.new
        reasons = {}
        reasons[:merged] = take(merged_reasons(open), taken)
        reasons[:agent_done] = take(agent_done_reasons(open), taken)
        reasons[:error_gone] = take(error_reasons(open), taken)
        pairs = duplicate_pairs(open, taken)
        reasons[:stale] = take(stale_reasons, taken)
        Result.ok(report(reasons, pairs))
      end

      private

      # Keeps the rows no earlier group claimed, oldest ticket first, and claims them.
      def take(rows, taken)
        kept = rows.reject { |id, _| taken.include?(id) }.sort_by { |id, _| @created.fetch(id) }
        taken.merge(kept.map(&:first))
        kept
      end

      def report(reasons, pairs)
        limit = Constants::TIDY_GROUP_LIMIT
        shown = reasons.transform_values { |rows| rows.first(limit) }
        shown_pairs = pairs.first(limit / 2)
        ids = shown.values.flatten(1).map(&:first) + shown_pairs.flat_map { |pair| pair.first(2) }
        records = @tickets.where(id: ids).preload(:status, :milestone, :project).index_by(&:id)

        groups = GROUPS.map do |key|
          next duplicates_group(shown_pairs, pairs.size, records) if key == :duplicates

          entries = shown.fetch(key).filter_map { |id, reason| Entry.new(ticket: records[id], reason:) if records[id] }
          Group.new(key:, entries:, total: reasons.fetch(key).size)
        end
        Report.new(groups:)
      end

      def duplicates_group(pairs, total, records)
        entries = pairs.filter_map do |ticket_id, twin_id, similarity|
          next unless records[ticket_id] && records[twin_id]

          Pair.new(ticket: records[ticket_id], twin: records[twin_id], similarity:,
                   reason: I18n.t("member.tickets.tidy.reasons.duplicates", similarity:))
        end
        Group.new(key: :duplicates, entries:, total:)
      end

      # A merged change and no change still open on the ticket: the work looks done.
      def merged_reasons(open)
        rows = ::Github::PullRequest.where(ticket_id: open.select(:id), state: %i[open merged])
                                    .pluck(:ticket_id, :state, :number)
        rows.group_by(&:first).filter_map do |ticket_id, requests|
          next if requests.any? { |request| request[1] == "open" }

          number = requests.map(&:last).max
          [ ticket_id, I18n.t("member.tickets.tidy.reasons.merged", number:) ]
        end
      end

      def agent_done_reasons(open)
        ::Agents::Workflow.where(ticket_id: open.select(:id), cancelled_at: nil).where.not(completed_at: nil)
                          .pluck(:ticket_id, :completed_at).map do |ticket_id, completed_at|
          [ ticket_id, I18n.t("member.tickets.tidy.reasons.agent_done", date: I18n.l(completed_at.to_date, format: :long)) ]
        end
      end

      # The linked error is marked resolved, or has not been seen for TIDY_ERROR_QUIET_AFTER.
      def error_reasons(open)
        quiet = ::Errors::Group.status_unresolved.where(last_seen_at: ...(@now - Constants::TIDY_ERROR_QUIET_AFTER))
        ::Errors::Group.status_resolved.or(quiet).where(ticket_id: open.select(:id))
                       .pluck(:ticket_id, :status, :last_seen_at).map do |ticket_id, status, last_seen_at|
          [ ticket_id, error_reason(status, last_seen_at) ]
        end
      end

      def error_reason(status, last_seen_at)
        return I18n.t("member.tickets.tidy.reasons.error_resolved") if status == "resolved"

        I18n.t("member.tickets.tidy.reasons.error_quiet", date: I18n.l(last_seen_at.to_date, format: :long))
      end

      # Last activity = the latest of creation, history event and comment.
      def stale_reasons
        cutoff = @now - Constants::TIDY_STALE_AFTER
        ids = @created.keys
        events = ::Ticketing::Event.where(ticket_id: ids).group(:ticket_id).maximum(:created_at)
        comments = ::Ticketing::Comment.where(ticket_id: ids).group(:ticket_id).maximum(:created_at)
        @created.filter_map do |ticket_id, created_at|
          last = [ created_at, events[ticket_id], comments[ticket_id] ].compact.max
          next if last >= cutoff

          days = ((@now - last) / 1.day).floor
          [ ticket_id, I18n.t("member.tickets.tidy.reasons.stale", count: days, date: I18n.l(last.to_date, format: :long)) ]
        end
      end

      # Pairs of open tickets of the same project whose stored embeddings are at least
      # DUPLICATE_GATE_SIMILARITY alike, closest first; a ticket joins one pair at most. One query on the
      # vectors already computed, over the TIDY_DUPLICATE_CANDIDATES most recently updated tickets.
      def duplicate_pairs(open, taken)
        ids = open.where.not(id: taken.to_a).where.not(embedding: nil).current_embedding
                  .reorder(updated_at: :desc).limit(Constants::TIDY_DUPLICATE_CANDIDATES).pluck(:id)
        return [] if ids.size < 2

        neighbours(ids).filter_map do |ticket_id, twin_id, distance|
          similarity = Embeddings::Similarity.percent(distance.to_f)
          next if similarity < Constants::DUPLICATE_GATE_SIMILARITY
          next if taken.include?(ticket_id) || taken.include?(twin_id)

          taken.merge([ ticket_id, twin_id ])
          [ ticket_id, twin_id, similarity ]
        end
      end

      # The bound is half a point looser than the threshold: the percentage is rounded before comparing.
      def neighbours(ids)
        max_distance = (100 - Constants::DUPLICATE_GATE_SIMILARITY + 0.5) / 100.0
        sql = ApplicationRecord.sanitize_sql([ NEIGHBOURS_SQL, { ids:, max_distance: } ])
        ApplicationRecord.connection.select_rows(sql)
      end
    end
  end
end
