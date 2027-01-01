# frozen_string_literal: true

module Home
  module Approvals
    # What Home::Approvals::Detail reads to build its review cards, read once for a whole selection instead of
    # once per key. The scope is Detail's own, so a key outside it is simply missing: same nil card. A single
    # key is a selection of one. CYRA-1048
    #
    #   SelectionPreload.new(account:, organization:, visible_tickets:, keys: ["review:…"])
    class SelectionPreload
      attr_reader :resolver

      def initialize(account:, organization:, visible_tickets:, keys:)
        ids = keys.map(&:to_s).select { |key| key.start_with?("review:") }.map { |key| key.delete_prefix("review:") }
        @tickets = review_tickets(visible_tickets, ids)
        @resolver = Authorization::Resolver.new(account: account, organization: organization)
      end

      def ticket(id) = @tickets[id.to_s.downcase]

      private

      # strict_loading(false): each of these records then goes through the single-card approval, which
      # reads its own associations one record at a time on purpose (see BulkApprove#approve).
      def review_tickets(visible_tickets, ids)
        return {} if ids.empty?

        visible_tickets.strict_loading(false).includes(:project, :status, :current_work_report)
                       .where(id: ids).index_by(&:id)
      end
    end
  end
end
