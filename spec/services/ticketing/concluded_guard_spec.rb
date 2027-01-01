# frozen_string_literal: true

require "rails_helper"

# A status can be closed and ask for a review at once: the ticket is over, so there is nothing left to decide.
RSpec.describe Ticketing::ConcludedGuard do
  let(:organization) { create(:organization) }
  let(:closed_in_review) { create(:ticket_status, :done, organization:, review_gate: true) }
  let(:ticket) { create(:ticket, organization:, status: closed_in_review) }
  let(:decision) { { organization:, ticket:, actor: ticket.reporter } }

  before { create(:ticket_status, :in_progress, organization:) }

  def expect_refusal(result)
    expect(result.error).to have_attributes(code: "R409-WORKFLOW-013", status: :conflict,
                                            message: I18n.t("member.home.actions.ticket_concluded"))
    expect(ticket.reload.status).to eq(closed_in_review)
    expect(ticket.events).to be_empty
  end

  it "refuses to approve a closed ticket" do
    expect_refusal(Ticketing::ApproveReview.call(**decision))
  end

  it "refuses to reject a closed ticket, for the same reason" do
    expect_refusal(Ticketing::RejectReview.call(**decision, reason: "Missing test"))
  end
end
