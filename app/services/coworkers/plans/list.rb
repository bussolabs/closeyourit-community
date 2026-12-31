# frozen_string_literal: true

module Coworkers
  module Plans
    class List < Operation
      private

      def perform
        page = @options.fetch(:page, 1)
        reject(:invalid) unless page.is_a?(Integer) && page.between?(1, 100_000)

        now = Agents::Leases::Clock.current
        pending = records.where(status: "pending", proposal_id: Assistant::Proposal.status_pending.select(:id))
                         .where("expires_at > ?", now)
        open = records.where(status: "approved", proposal_id: Assignment.open_work.select(:proposal_id))
        rows = Delegations::Visibility.readable(pending.or(open)).order(Arel.sql("CASE status WHEN 'pending' THEN 0 ELSE 1 END"))
                      .order(run_id: :asc, created_at: :desc, id: :desc).offset((page - 1) * SIZE).limit(SIZE + 1).to_a
        { plans: rows.first(SIZE).map(&:snapshot), more: rows.size > SIZE, page: }
      end
    end
  end
end
