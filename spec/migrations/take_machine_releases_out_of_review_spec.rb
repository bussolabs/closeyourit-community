# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261130120000_take_machine_releases_out_of_review")

RSpec.describe TakeMachineReleasesOutOfReview do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let!(:in_progress) { create(:ticket_status, :in_progress, organization:, position: 1) }
  let!(:in_review) { create(:ticket_status, :in_review, organization:, position: 2) }

  def releasing(**attributes)
    ticket = create(:ticket, organization:, project:, with_agent_workflow: true)
    ticket.update_columns(status_id: in_review.id)
    ticket.agent_workflow.update_columns(autopilot_approved_at: 1.hour.ago, closer_staging_verified_at: 30.minutes.ago,
                                         **attributes)
    ticket
  end

  def migrate(direction = :up)
    ActiveRecord::Migration.suppress_messages { described_class.new.public_send(direction) }
  end

  it "takes a release the machine is still running out of review" do
    ticket = releasing

    migrate

    expect(ticket.reload.status_id).to eq(in_progress.id)
    expect(ticket.events.last.data.dig("status", "to")).to eq(in_progress.label)
  end

  it "leaves in review a release waiting for a person's go-ahead" do
    ticket = releasing(blocked_at: Time.current, blocked_phase: "closer_production",
                       blocked_kind: "production_approval", blocked_reason: "production_approval")

    migrate

    expect(ticket.reload.status_id).to eq(in_review.id)
  end

  it "leaves in review a release that was cancelled" do
    ticket = releasing(cancelled_at: Time.current)

    migrate

    expect(ticket.reload.status_id).to eq(in_review.id)
  end

  it "puts the ticket back in review on the way down" do
    ticket = releasing
    migrate

    migrate(:down)

    expect(ticket.reload.status_id).to eq(in_review.id)
    expect(ticket.events.where(action: "status_changed")).to be_empty
  end
end
