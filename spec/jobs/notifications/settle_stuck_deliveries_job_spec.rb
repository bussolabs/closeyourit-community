# frozen_string_literal: true

require "rails_helper"

# CYRA-1225 — no email notification stays «being delivered» for good, yet time alone proves nothing:
# a row is closed only when its job can no longer send it. Closing never resends anything.
RSpec.describe Notifications::SettleStuckDeliveriesJob, type: :job do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let(:job_ids) { [] }

  # The test database is shared between worktrees: only this example's queue rows are touched.
  after { SolidQueue::Job.where(active_job_id: job_ids).destroy_all }

  def in_flight(started: 20.minutes.ago, job_id: nil, **attributes)
    create(:alerting_notification, :email, account: account, organization: organization, status: :pending,
                                           delivered_at: nil, delivery_started_at: started,
                                           delivery_job_id: job_id, **attributes)
  end

  def queue_job(scheduled_at: nil)
    SecureRandom.uuid.tap do |id|
      job_ids << id
      SolidQueue::Job.create!(queue_name: "mailers", class_name: "MailDeliveryJob", active_job_id: id,
                              scheduled_at: scheduled_at)
    end
  end

  # AC-4 — an email «being delivered» for 20 minutes whose job is gone is failed.
  it "fails a notification stuck for 20 minutes whose job is gone" do
    stuck = in_flight(job_id: SecureRandom.uuid)

    described_class.perform_now

    expect(stuck.reload).to be_status_failed
  end

  it "fails a notification whose email was never enqueued" do
    stuck = in_flight(job_id: nil)

    described_class.perform_now

    expect(stuck.reload).to be_status_failed
  end

  # AC-2 / AC-5 — the alerts of a digest go back to the next digest: none failed, none lost.
  it "puts the alerts of a stuck digest back in the next digest, which sends them" do
    rows = Array.new(2) { in_flight(job_id: SecureRandom.uuid, digest_bucket: :daily) }

    described_class.perform_now

    expect(rows.map(&:reload)).to all(be_status_queued)
    expect { Notifications::DigestJob.perform_now("daily", "email") }
      .to have_enqueued_mail(Notifications::DigestMailer, :summary).once
    expect(rows.map(&:reload)).to all(be_status_pending)
  end

  it "fails the alerts of a stuck quiet-hours release: they have no digest to go back to" do
    released = in_flight(job_id: SecureRandom.uuid, digest_bucket: nil)

    described_class.perform_now

    expect(released.reload).to be_status_failed
    expect(released.digest_bucket).to be_nil
  end

  describe "jobs that can still send" do
    it "keeps a notification whose job is still waiting in the queue" do
      row = in_flight(job_id: queue_job)

      described_class.perform_now

      expect(row.reload).to be_status_pending
    end

    it "keeps a notification whose job is scheduled for a retry" do
      row = in_flight(job_id: queue_job(scheduled_at: 1.minute.from_now))

      described_class.perform_now

      expect(row.reload).to be_status_pending
    end

    it "keeps a notification whose job is running" do
      job_id = queue_job
      record = SolidQueue::Job.find_by!(active_job_id: job_id)
      process = SolidQueue::Process.create!(kind: "Worker", name: "settle-spec-#{job_id}", pid: Process.pid,
                                            last_heartbeat_at: Time.current)
      SolidQueue::ClaimedExecution.claiming([ record.id ], process.id) { record.ready_execution.destroy! }
      row = in_flight(job_id: job_id)

      described_class.perform_now

      expect(row.reload).to be_status_pending
      expect(record.reload.claimed_execution).to be_present
    ensure
      SolidQueue::ClaimedExecution.where(process_id: process.id).delete_all if process
      process&.delete
    end

    it "closes a notification whose job failed for good" do
      job_id = queue_job
      SolidQueue::FailedExecution.create!(job: SolidQueue::Job.find_by!(active_job_id: job_id), error: "boom")
      row = in_flight(job_id: job_id)

      described_class.perform_now

      expect(row.reload).to be_status_failed
    end

    it "closes a notification whose job finished without sending" do
      job_id = queue_job
      SolidQueue::Job.find_by!(active_job_id: job_id).update!(finished_at: Time.current)
      row = in_flight(job_id: job_id)

      described_class.perform_now

      expect(row.reload).to be_status_failed
    end
  end

  describe "what it leaves alone" do
    it "an email handed to the post less than 15 minutes ago" do
      recent = in_flight(started: 10.minutes.ago)

      described_class.perform_now

      expect(recent.reload).to be_status_pending
    end

    it "a notification already sent, failed, held or waiting for its digest" do
      others = %i[sent failed held queued].map { |status| in_flight(status: status) }

      described_class.perform_now

      expect(others.map { |row| row.reload.status }).to eq(%w[sent failed held queued])
    end

    it "a row from before delivery tracking existed, which has no start time" do
      legacy = in_flight(started: nil)

      described_class.perform_now

      expect(legacy.reload).to be_status_pending
    end

    it "Telegram notifications" do
      telegram = in_flight(via: :telegram)

      described_class.perform_now

      expect(telegram.reload).to be_status_pending
    end
  end

  # R-2 — an email that leaves after it was closed is still an email that arrived.
  it "a late confirmation of the post brings a failed notification back to sent" do
    stuck = in_flight(job_id: SecureRandom.uuid)
    described_class.perform_now
    message = Mail.new
    message[Notifications::DeliveryObserver::HEADER] = stuck.id

    Notifications::DeliveryObserver.delivered_email(message)

    expect(stuck.reload).to be_status_sent
  end

  it "is scheduled every 5 minutes in production" do
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production")

    expect(schedule).to include(
      "settle_stuck_deliveries" => a_hash_including("class" => described_class.name, "queue" => "notifications",
                                                    "schedule" => "every 5 minutes")
    )
  end
end
