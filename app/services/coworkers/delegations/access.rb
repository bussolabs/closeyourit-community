# frozen_string_literal: true

module Coworkers
  module Delegations
    class Access < ApplicationService
      View = Data.define(:team_id, :project_id, :puck_id, :parent_puck_id, :assignment_id)

      def initialize(account:, organization:, delegation_id:)
        @account = account
        @organization = organization
        @id = delegation_id
      end

      def call
        return unavailable unless Rails.env.local? && !Coworkers.remote? && @account&.human? && @organization
        return unavailable unless @id.is_a?(String) && Assignments::Claim::UUID.match?(@id)

        ApplicationRecord.uncached do
          Delegation.transaction(requires_new: true) do
            device = Device.macs.live.lock.find_by!(account: @account, organization: @organization)
            active = Assignment.where(account_id: @account.id, organization: @organization, check_device_id: device.id,
                                      status: "reserved", stop_requested_at: nil)
            item = Delegation.where(assignment_id: active.select(:id), resumed_at: nil).find(@id)
            current(item, device)
          end
        end
      rescue ActiveRecord::RecordNotFound
        unavailable
      end

      private

      def current(item, device)
        work = item.assignment
        return unavailable unless item.delegated_at && item.delegated_at + Assignments::Preview::CHECK_LIMIT > Agents::Leases::Clock.current

        # A reserved claim revalidates the current attempt without extending it or consuming another slot.
        result = Assignments::Claim.call(device:, organization: @organization, account: @account, ticket_id: work.ticket_id,
                                          proposal_id: work.proposal_id, version: work.version, attempt_id: item.attempt_id)
        return unavailable if result.err?

        branch = PlanBranch.find_by!(proposal_id: work.proposal_id)
        roles = branch.terms.fetch("mandate").last
        Result.ok(View.new(item.team_id, work.project_id, item.puck_id, roles[-2].first, work.id))
      end

      def unavailable = Teams::Access.unavailable
    end
  end
end
