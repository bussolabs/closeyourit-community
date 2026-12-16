# frozen_string_literal: true

require "rails_helper"

RSpec.describe "New error email limit" do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization: organization) }
  let!(:account) do
    create(:account).tap { |person| create(:membership, account: person, organization: organization, role: :owner) }
  end
  let!(:rule) { create(:alerting_rule, organization: organization) }

  def evaluate(group = create(:error_group, project: project), **options)
    Alerting::Evaluate.call(event_type: "error_new", subject_type: "Errors::Group", subject_id: group.id,
                           project_id: group.project_id, level: Errors::Group.levels.fetch("error"), **options)
  end

  def email_rows
    Alerting::Notification.where(account: account, rule: rule, via: :email)
  end

  [ 0, 1, 10, 11, 200 ].each do |size|
    it "delivers at most ten immediate emails and one summary for #{size} distinct errors" do
      freeze_time do
        size.times { evaluate }
        expect(email_rows.status_pending.count).to eq([ size, 10 ].min)
        expect(Alerting::Notification.where(account: account, rule: rule, via: :in_app).count).to eq(size)
        expect(Alerting::ErrorEmailEntry.count).to eq(size)
        Alerting::ErrorEmailSummaryJob.perform_now
        expect(email_rows.where(subject_type: "Alerting::ErrorEmailWindow")).to be_empty
        travel 10.minutes
        2.times { Alerting::ErrorEmailSummaryJob.perform_now }
        summaries = email_rows.where(subject_type: "Alerting::ErrorEmailWindow")
        expect(summaries.count).to eq(size > 10 ? 1 : 0)
        if size > 10
          expect(summaries.sole.title).to include((size - 10).to_s)
          expect(summaries.sole.url).to eq(Notifications::Link.error_summary_path)
        end
        expect(email_rows.status_pending.count).to eq([ size, 10 ].min + (size > 10 ? 1 : 0))
        expect { perform_enqueued_jobs(only: MailDeliveryJob) }
          .to change(ActionMailer::Base.deliveries, :size).by([ size, 10 ].min + (size > 10 ? 1 : 0))
        evaluate
        expect(email_rows.status_pending.count).to eq(1)
      end
    end
  end

  it "starts a full rolling window at the first admitted error and schedules its expiry" do
    travel_to Time.zone.parse("2026-11-30 12:04:59") do
      evaluate
      window = Alerting::ErrorEmailWindow.sole
      expect(window.expires_at).to eq(10.minutes.from_now)
      expect(Alerting::ErrorEmailSummaryJob).to have_been_enqueued.with(window.id).at(window.expires_at)
    end
  end

  it "does not count duplicate errors across the existing throttle buckets" do
    freeze_time do
      group = create(:error_group, project: project)
      2.times { evaluate(group) }
      travel 5.minutes
      evaluate(group)
      expect(Alerting::ErrorEmailEntry.count).to eq(1)
      expect(email_rows.status_pending.count).to eq(1)
    end
  end

  it "excludes unhandled crashes and leaves other event types unchanged" do
    11.times { evaluate }
    evaluate(handled: false)
    create(:alerting_rule, organization: organization, event_type: :error_regression)
    11.times do
      group = create(:error_group, project: project)
      Alerting::Evaluate.call(event_type: "error_regression", subject_type: "Errors::Group",
                             subject_id: group.id, project_id: project.id)
    end
    expect(email_rows.status_pending.count).to eq(11)
    expect(Alerting::ErrorEmailEntry.count).to eq(11)
    expect(Alerting::Notification.via_email.event_error_regression.status_pending.count).to eq(11)
  end

  it "keeps independent allowances for rules and recipients" do
    10.times { evaluate }
    other_account = create(:account)
    create(:membership, organization: organization, account: other_account, role: :member)
    create(:project_membership, project: project, account: other_account)
    other_rule = create(:alerting_rule, organization: organization)
    evaluate
    expect(email_rows.status_pending.count).to eq(10)
    expect(Alerting::Notification.via_email.where(rule: other_rule).status_pending.count).to eq(2)
    expect(Alerting::Notification.via_email.where(account: other_account, rule: rule).status_pending.count).to eq(1)
  end

  it "does not count email disabled by personal preferences" do
    preference = create(:alerting_preference, organization: organization, account: account, email_enabled: false)
    evaluate
    preference.update!(email_enabled: true, errors_enabled: false)
    evaluate
    preference.update!(errors_enabled: true, min_level: "fatal")
    evaluate
    expect(Alerting::ErrorEmailWindow.count).to eq(0)
    expect(email_rows.count).to eq(0)
    expect(Alerting::Notification.via_in_app.count).to eq(3)
  end

  it "does not count held or periodic email" do
    freeze_time do
      preference = create(:alerting_preference, organization: organization, account: account,
                          quiet_hours_start: Time.current.hour, quiet_hours_end: (Time.current.hour + 1) % 24,
                          quiet_hours_tz: Time.zone.name)
      evaluate
      preference.update!(email_cadences: { "error_new" => "daily" })
      evaluate
      expect(email_rows.status_held.count).to eq(1)
      expect(email_rows.status_queued.count).to eq(1)
      expect(Alerting::ErrorEmailWindow.count).to eq(0)
    end
  end

  it "counts only email used after Telegram fails" do
    account.update!(telegram_chat_id: "123", telegram_linked_at: Time.current)
    create(:alerting_preference, organization: organization, account: account, telegram_enabled: true,
           telegram_cadences: { "error_new" => "immediate" })
    allow(Telegram::Send).to receive(:call).and_return(Result.ok(nil))
    evaluate
    expect(Alerting::ErrorEmailWindow.count).to eq(0)
    allow(Telegram::Send).to receive(:call).and_return(Result.err(:unavailable))
    evaluate
    expect(Alerting::ErrorEmailEntry.count).to eq(1)
  end

  it "does not return consumed slots when an error is deleted" do
    group = create(:error_group, project: project)
    evaluate(group)
    group.destroy!
    10.times { evaluate }
    expect(Alerting::ErrorEmailWindow.sole.immediate_count).to eq(10)
    expect(Alerting::ErrorEmailEntry.where(immediate: false).count).to eq(1)
  end

  it "keeps another organization's allowance independent" do
    10.times { evaluate }
    other = create(:organization)
    create(:membership, organization: other, account: account, role: :owner)
    other_rule = create(:alerting_rule, organization: other)
    other_project = create(:project, organization: other)
    evaluate(create(:error_group, project: other_project))
    expect(Alerting::Notification.via_email.where(rule: other_rule).status_pending.count).to eq(1)
    expect(Alerting::ErrorEmailWindow.where(rule: other_rule).sole.immediate_count).to eq(1)
  end
end
