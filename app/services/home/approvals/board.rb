# frozen_string_literal: true

module Home
  module Approvals
    # The queue as a table: its rows grouped by kind of decision and cut into pages. Not a second queue: rows, gates
    # and counts stay in Queue, which arrives already made. Read only: it returns a value object. CYRA-592
    #
    #   Home::Approvals::Board.call(batch: queue_batch, page: 1, per: 25) → Plan
    class Board < ApplicationService
      # The groups follow the order of the state filter, so the board and the menu agree. CYRA-899
      STATE_ORDER = Queue::STATES.each_with_index.to_h.freeze

      # One kind of decision and its rows ON THE OPEN PAGE: its count is what is being looked at, not a total the
      # page does not show. CYRA-899
      Group = Data.define(:state, :rows) do
        def size = rows.size
      end

      # `page` = the rows of the open page (Pagination::Result), `groups` = the same rows by kind.
      Plan = Data.define(:page, :groups)

      # Inside a group the oldest is on top; `sort: "wait"` turns it round, the shortest wait first. CYRA-998
      def initialize(batch:, page: 1, per: Pagination::DEFAULT_PER, sort: nil)
        @batch = batch
        @page = page
        @per = per
        @direction = sort.to_s == "wait" ? -1 : 1
      end

      def call
        rows = @batch.items.sort_by { |item| [ STATE_ORDER.fetch(item.state), item.sort_at.to_f * @direction ] }
        page = Pagination.from_array(rows, page: @page, per: @per)
        groups = page.records.chunk_while { |before, after| before.state == after.state }
                     .map { |chunk| Group.new(state: chunk.first.state, rows: chunk) }
        Plan.new(page: page, groups: groups)
      end
    end
  end
end
