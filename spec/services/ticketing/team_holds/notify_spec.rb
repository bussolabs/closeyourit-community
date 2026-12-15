# frozen_string_literal: true

require "rails_helper"

# CYRA-1310 — a customer ran into a review the team's run holds: the team hears it, once per hold.
RSpec.describe Ticketing::TeamHolds::Notify do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:assignee) { member }
  let(:customer) { member(role: :customer) }
  let(:ticket) { create(:ticket, organization:, project:, with_agent_workflow: true).tap { |record| record.update!(assignee:) } }
  let(:workflow) do
    ticket.agent_workflow.tap do |record|
      record.update!(triage_started_at: 5.hours.ago, autopilot_completed_at: 2.hours.ago,
                     candidate_verified_at: 2.hours.ago, autopilot_approved_at: 1.hour.ago)
    end
  end

  def member(role: :member)
    create(:account, locale: "it").tap do |account|
      create(:membership, account:, organization:, role:)
      create(:project_membership, account:, project:)
    end
  end

  def notify = described_class.call(ticket:, workflow:, customer:)

  def notices(account, via: :in_app)
    Alerting::Notification.where(account:, event_type: :ticket_team_hold_hit, via:)
  end

  it "tells the assignee which ticket and who is waiting" do
    notify

    notice = notices(assignee).sole
    expect(notice.subject).to eq(ticket)
    expect(notice.url).to eq(Rails.application.routes.url_helpers.member_ticket_path(ticket))
    expect(notice.title).to include(ticket.code)
    expect(notice.body).to include(customer.name)
  end

  it "sends nothing new on the same hold" do
    notify

    expect { notify }.not_to(change { notices(assignee).count })
  end

  it "never notifies a customer, even when it is on the ticket" do
    ticket.update!(reviewer: customer)

    notify

    expect(notices(customer)).to be_empty
  end

  it "uses only in-app delivery even when other channels are enabled" do
    notify

    expect(notices(assignee).count).to eq(1)
    expect(notices(assignee, via: :email)).to be_empty
    expect(notices(assignee, via: :telegram)).to be_empty
  end

  it "always includes current administrators and the owner, even with an assignee" do
    admin = member(role: :admin)
    owner = member(role: :owner)
    notify
    expect(notices(admin).count).to eq(1)
    expect(notices(owner).count).to eq(1)
  end

  it "excludes administrators without project visibility and former members" do
    admin = member(role: :admin)
    Connections::ProjectMembership.where(account: admin, project:).delete_all
    ticket
    Connections::Membership.find_by!(account: assignee, organization:).destroy!
    notify
    expect(notices(admin)).to be_empty
    expect(notices(assignee)).to be_empty
  end

  it "excludes service accounts and a reviewer who is not an administrator" do
    reviewer = member
    service = create(:account, :service)
    create(:membership, account: service, organization:, role: :admin)
    create(:project_membership, account: service, project:)
    ticket.update!(reviewer:)
    notify
    expect(notices(service)).to be_empty
    expect(notices(reviewer)).to be_empty
  end

  it "does not notify an administrator of another organization" do
    outsider = create(:account)
    create(:membership, account: outsider, organization: create(:organization), role: :admin)
    notify
    expect(notices(outsider)).to be_empty
  end

  it "deduplicates an administrator who is also assigned and distinguishes subsecond stops" do
    Connections::Membership.find_by!(account: assignee, organization:).update!(role: :admin)
    workflow.update!(blocked_at: Time.current.change(usec: 100_000), blocked_phase: "autopilot", blocked_kind: "agent_blocked", blocked_reason: "Needs review")
    notify
    notify
    expect(notices(assignee).count).to eq(1)
    workflow.update!(blocked_at: workflow.blocked_at + 0.1.seconds)
    expect { notify }.to change { notices(assignee).count }.by(1)
  end

  it "keeps the notice in the notification center only when ticket notices are switched off" do
    create(:alerting_preference, account: assignee, organization:, tickets_enabled: false)

    notify

    expect(notices(assignee).count).to eq(1)
    expect(notices(assignee, via: :email)).to be_empty
  end
end
