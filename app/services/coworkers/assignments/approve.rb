# frozen_string_literal: true

module Coworkers
  module Assignments
    # Only the operator who inspected the complete receipt supplies it back to Confirm.
    class Approve < ApplicationService
      def initialize(organization:, account:, receipt:)
        @organization = organization
        @account = account
        @receipt = receipt
      end

      def call
        return Route.conflict unless Rails.env.local? && @account&.human? && @organization
        return Route.conflict unless @receipt.is_a?(Hash) && @receipt["proposal_id"].is_a?(String)

        proposal = Assistant::Proposal.find_by(id: @receipt["proposal_id"], account: @account, organization: @organization)
        return Route.conflict unless proposal && Preview.local?(proposal)

        Assistant::Proposals::Confirm.call(proposal:, account: @account, organization: @organization,
                                            assignment_receipt: @receipt)
      end
    end
  end
end
