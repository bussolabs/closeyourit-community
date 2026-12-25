# frozen_string_literal: true

require "rails_helper"

RSpec.describe Alerting::ErrorEmailSummary do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization: organization) }
  let(:account) { create(:account, locale: "en") }
  let!(:membership) { create(:membership, account: account, organization: organization, role: :member) }
  let!(:access) { create(:project_membership, account: account, project: project) }
  let(:rule) { create(:alerting_rule, organization: organization) }
  let(:window) { Alerting::ErrorEmailWindow.create!(rule: rule, account: account, expires_at: 1.minute.ago) }

  before do
    2.times { window.entries.create!(group: create(:error_group, project: project), immediate: false) }
  end

  def prepare
    Alerting::ErrorEmailSummaryJob.perform_now(window.id)
    window.summary_notification
  end

  it "checks access again before preparation" do
    access.destroy!
    expect(prepare).to be_nil
    expect(window.reload.closed_at).to be_present
  end

  it "counts only projects still visible at delivery" do
    # Fixed: a random name such as "It" is also part of the text around it.
    other = create(:project, organization: organization, name: "Checkout service")
    other_access = create(:project_membership, account: account, project: other)
    window.entries.create!(group: create(:error_group, project: other), immediate: false)
    notification = prepare
    expect(notification.title).to eq("3 more new errors")
    other_access.destroy!
    email = Alerting::AlertsMailer.error_summary(notification)
    expect(email.subject).to include("2 more new errors")
    expect(email.text_part.decoded).not_to include(other.name)
  end

  it "sends nothing when project access is revoked after enqueue" do
    notification = prepare
    access.destroy!
    expect { Alerting::AlertsMailer.error_summary(notification).deliver_now }.not_to change(ActionMailer::Base.deliveries, :size)
    expect(notification.reload).to be_status_skipped
  end

  it "excludes a removed member even when the project membership survives" do
    notification = prepare
    membership.destroy!
    expect(described_class.refresh(notification)).to be(false)
    expect(notification.reload).to be_status_skipped
  end

  it "checks rule changes and disabled personal email at expiry" do
    rule.update!(enabled: false)
    expect(prepare).to be_nil
  end

  it "checks personal preferences again before delivery" do
    notification = prepare
    create(:alerting_preference, organization: organization, account: account, email_enabled: false)
    expect(described_class.refresh(notification)).to be(false)
  end

  it "defers to quiet hours and rechecks visibility in the held digest" do
    freeze_time do
      create(:alerting_preference, organization: organization, account: account,
             quiet_hours_start: Time.current.hour, quiet_hours_end: (Time.current.hour + 1) % 24,
             quiet_hours_tz: Time.zone.name)
      notification = prepare
      expect(notification).to be_status_held
      travel 2.hours
      Notifications::ReleaseHeldJob.perform_now
      access.destroy!
      expect { Notifications::DigestMailer.summary(account, organization, [ notification ]).deliver_now }
        .not_to change(ActionMailer::Base.deliveries, :size)
      expect(notification.reload).to be_status_skipped
    end
  end

  it "uses the selected periodic digest and rechecks permissions when it sends" do
    create(:alerting_preference, organization: organization, account: account,
           email_cadences: { "error_new" => "daily" })
    notification = prepare
    expect(notification).to be_status_queued
    expect(notification.digest_bucket).to eq("daily")
    Notifications::DigestJob.perform_now("daily", "email")
    access.destroy!
    expect { Notifications::DigestMailer.summary(account, organization, [ notification ]).deliver_now }
      .not_to change(ActionMailer::Base.deliveries, :size)
  end

  it "sends a periodic summary only once across repeated digest delivery jobs" do
    create(:alerting_preference, organization: organization, account: account,
           email_cadences: { "error_new" => "daily" })
    notification = prepare
    Notifications::EmailInFlight.start([ notification.id ])
    expect do
      2.times do
        MailDeliveryJob.perform_now("Notifications::DigestMailer", "summary", "deliver_now",
                                                  args: [ account, organization, [ notification ] ])
      end
    end.to change(ActionMailer::Base.deliveries, :size).by(1)
    expect(notification.reload).to be_status_sent
  end

  it "requeues a summary if a periodic cadence is chosen after preparation" do
    notification = prepare
    create(:alerting_preference, organization: organization, account: account,
           email_cadences: { "error_new" => "weekly" })
    expect(described_class.refresh(notification)).to be(false)
    expect(notification.reload).to be_status_queued
    expect(notification.digest_bucket).to eq("weekly")
  end

  it "recovers a pending summary whose enqueue was never recorded" do
    notification = prepare
    notification.update!(delivery_job_id: nil, delivery_started_at: 16.minutes.ago)
    expect { Alerting::ErrorEmailSummaryJob.perform_now }
      .to have_enqueued_mail(Alerting::AlertsMailer, :error_summary)
    expect(notification.reload.delivery_job_id).to be_present
  end

  it "renders the count and list link in both formats and languages" do
    notification = prepare
    { "en" => "2 more new errors", "it" => "2 altri errori nuovi" }.each do |locale, title|
      account.update!(locale: locale)
      notification.reload
      mail = Alerting::AlertsMailer.error_summary(notification)
      expect(mail.subject).to include(title)
      expect(mail.html_part.decoded).to include(title, "/member/monitoring/error?ft=1&amp;range=custom")
      expect(mail.text_part.decoded).to include(title, "/member/monitoring/error?ft=1&range=custom")
      expect(mail.text_part.decoded).not_to include(project.name)
    end
  end

  it "recovers an interrupted preparation without preparing a second summary" do
    allow(Alerting::AlertsMailer).to receive(:error_summary).and_raise("enqueue failed")
    expect { prepare }.to raise_error("enqueue failed")
    expect(window.reload.closed_at).to be_nil
    allow(Alerting::AlertsMailer).to receive(:error_summary).and_call_original
    2.times { Alerting::ErrorEmailSummaryJob.perform_now }
    expect(Alerting::Notification.where(subject: window).count).to eq(1)
  end

  it "recovers a failed enqueue and serializes repeated delivery jobs" do
    notification = prepare
    notification.update!(status: :failed, delivery_job_id: nil)
    Alerting::ErrorEmailSummaryJob.perform_now
    expect(notification.reload).to be_status_pending
    2.times do
      MailDeliveryJob.perform_now("Alerting::AlertsMailer", "error_summary", "deliver_now", args: [ notification ])
    end
    expect(notification.reload).to be_status_sent
    expect(ActionMailer::Base.deliveries.count { |mail| mail.subject.include?("2 more new errors") }).to eq(1)
  end

  it "uses independent concurrency slots for recovery and individual summaries" do
    jobs = [ Alerting::ErrorEmailSummaryJob.new, Alerting::ErrorEmailSummaryJob.new(window.id),
             Alerting::ErrorEmailSummaryJob.new(SecureRandom.uuid) ]
    expect(jobs.map(&:concurrency_key).uniq.size).to eq(3)
    expect(Alerting::ErrorEmailSummaryJob.new(window.id).concurrency_key).to eq(jobs.second.concurrency_key)
  end

  it "retains closed windows without an approved retention period" do
    notification = prepare
    window.update!(closed_at: 31.days.ago)
    notification.update!(status: :sent)
    Alerting::ErrorEmailSummaryJob.perform_now
    expect(Alerting::ErrorEmailWindow.exists?(window.id)).to be(true)
  end
end
