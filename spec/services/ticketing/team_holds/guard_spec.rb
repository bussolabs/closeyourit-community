# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ticketing::TeamHolds::Guard do
  include ActiveJob::TestHelper
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:review) { create(:ticket_status, :in_review, organization:) }
  let(:done) { create(:ticket_status, :done, organization:) }
  let(:customer) { create(:account) }
  let(:owner) { create(:account) }
  let(:ticket) { create(:ticket, organization:, project:, status: review, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }

  before do
    create(:membership, account: customer, organization:, role: :customer)
    create(:membership, account: owner, organization:, role: :owner)
    workflow.update!(triage_started_at: 30.days.ago, approved_at: 29.days.ago, autopilot_started_at: 29.days.ago,
                     blocked_at: 28.days.ago, blocked_phase: "autopilot", blocked_kind: "agent_blocked", blocked_reason: "Needs review")
    done
  end

  def approve
    Ticketing::ApproveReview.call(organization:, ticket:, actor: customer)
  end

  def change_status
    Ticketing::ChangeStatus.call(organization:, ticket:, actor: customer, status_id: done.id, channel: :web)
  end

  def notices
    Alerting::Notification.where(account: owner, event_type: :ticket_team_hold_hit)
  end

  it "protects both paths after activity expires and shares one notification per hold" do
    expect(workflow.work_in_progress?).to be(false)
    expect(approve.error.message).to eq(I18n.t("member.tickets.errors.team_holds_ticket"))
    expect(change_status.error.message).to eq(I18n.t("member.tickets.errors.team_holds_ticket"))
    perform_enqueued_jobs(only: Ticketing::TeamHolds::NotifyJob)
    expect(ticket.reload.status).to eq(review)
    expect(notices.count).to eq(1)
  end

  it "recognizes an unresolved failed review without an explicit block" do
    workflow.update!(blocked_at: nil, blocked_phase: nil, blocked_kind: nil, blocked_reason: nil)
    create(:agent_attempt, workflow:, phase: "autopilot", status: :review_failed,
                           created_at: 28.days.ago, updated_at: 28.days.ago)
    expect(workflow.work_in_progress?).to be(false)
    expect(approve).to be_err
    expect(change_status).to be_err
    perform_enqueued_jobs(only: Ticketing::TeamHolds::NotifyJob)
    expect(notices.count).to eq(1)
    expect(ticket.reload.status).to eq(review)
  end

  it "retains the queued notice through nested rollbacks and delivers after the refusal" do
    expect(Ticketing::TeamHolds::NotifyJob.enqueue_after_transaction_commit).to be(false)
    ApplicationRecord.transaction(requires_new: true) do
      ApplicationRecord.transaction(requires_new: true) do
        expect(change_status).to be_err
        raise ActiveRecord::Rollback
      end
      raise ActiveRecord::Rollback
    end
    expect(notices).to be_empty
    perform_enqueued_jobs(only: Ticketing::TeamHolds::NotifyJob)
    expect(notices.count).to eq(1)
    expect(ticket.reload.status).to eq(review)
  end

  it "checks current membership when the queued notice is delivered" do
    approve
    Connections::Membership.find_by!(account: owner, organization:).destroy!
    perform_enqueued_jobs(only: Ticketing::TeamHolds::NotifyJob)
    expect(notices).to be_empty
  end

  it "persists the notice job in Solid Queue through enclosing primary rollbacks" do
    customer
    owner
    ticket
    job_class = Ticketing::TeamHolds::NotifyJob
    allow(job_class).to receive(:queue_adapter).and_return(ActiveJob::QueueAdapters::SolidQueueAdapter.new)
    queued = nil

    ApplicationRecord.transaction(requires_new: true) do
      ApplicationRecord.transaction(requires_new: true) do
        expect(change_status).to be_err
        queued = SolidQueue::Job.where(class_name: job_class.name).order(:id).last!
        raise ActiveRecord::Rollback
      end
      raise ActiveRecord::Rollback
    end

    expect(queued.reload).to be_persisted
    ActiveJob::Base.execute(queued.arguments)
    expect(notices.count).to eq(1)
    expect(ticket.reload.status).to eq(review)
  ensure
    queued&.destroy!
  end

  it "rechecks the assignee and project visibility after enqueueing" do
    former_assignee = create(:account)
    current_assignee = create(:account)
    admin = create(:account)
    create(:membership, account: former_assignee, organization:)
    create(:membership, account: current_assignee, organization:)
    create(:membership, account: admin, organization:, role: :admin)
    create(:project_membership, account: current_assignee, project:)
    access = create(:project_membership, account: admin, project:)
    ticket.update!(assignee: former_assignee)

    approve
    ticket.update!(assignee: current_assignee)
    access.destroy!
    perform_enqueued_jobs(only: Ticketing::TeamHolds::NotifyJob)

    recipients = Alerting::Notification.where(subject: ticket, event_type: :ticket_team_hold_hit).pluck(:account_id)
    expect(recipients).to contain_exactly(owner.id, current_assignee.id)
  end

  it "does not classify a cancelled release as an active hold" do
    workflow.update!(cancelled_at: Time.current, closer_staging_verified_at: 1.day.ago)
    expect(workflow.release_interrupted?).to be(true)
    expect(described_class.held?(workflow)).to be(false)
    expect(approve).to be_ok
    expect(ticket.reload.status).to eq(done)
    expect(notices).to be_empty
  end
end
