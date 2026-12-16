# frozen_string_literal: true

require "rails_helper"
require "aws-sdk-sesv2"

# CYRA-1225 — every email goes through MailDeliveryJob: a passing fault of the post is retried, at most
# ApplicationJob::MAX_ATTEMPTS times, and an email given up closes its notification instead of leaving
# it «being delivered». The faults are those of both posts used in production: SES and SMTP.
RSpec.describe MailDeliveryJob do
  include ActiveJob::TestHelper

  let(:organization) { create(:organization) }
  let(:account) do
    create(:account).tap { |a| create(:membership, account: a, organization: organization, role: :member) }
  end
  let(:notification) { email_notification }

  def email_notification(**attributes)
    create(:alerting_notification, :email, account: account, organization: organization,
                                           title: "Guasto", body: "corpo", url: "/member/home",
                                           status: :pending, delivered_at: nil,
                                           delivery_started_at: Time.current, **attributes)
  end

  def ses_error(klass, status)
    response = Seahorse::Client::Http::Response.new(status_code: status)
    klass.new(Seahorse::Client::RequestContext.new(http_response: response), "ses answer")
  end

  # The post fails with the given errors, one per attempt, then sends. `attempts` counts every try.
  def post_fails_with(*errors)
    @attempts = 0
    allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_wrap_original do |original, mail|
      @attempts += 1
      error = errors[@attempts - 1]
      raise error if error

      original.call(mail)
    end
  end

  def run_next_attempt = ActiveJob::Base.execute(enqueued_jobs.shift)

  it "sends every email of the product, not Rails' own job" do
    expect(ApplicationMailer.delivery_job).to eq(described_class)
    expect(Alerting::AlertsMailer.delivery_job).to eq(described_class)
    expect(Notifications::DigestMailer.delivery_job).to eq(described_class)
    expect { Auth::PasswordsMailer.reset(account).deliver_later }.to have_enqueued_job(described_class)
  end

  # CYRA-1267 AC-2 — the email goes to its own queue, served before the generic one.
  it "puts every email on the mailers queue, not on the generic one" do
    expect { Auth::PasswordsMailer.reset(account).deliver_later }
      .to have_enqueued_job(described_class).on_queue("mailers")
    expect { Connections::InvitationsMailer.invite(create(:invitation, organization: organization)).deliver_later }
      .to have_enqueued_job(described_class).on_queue("mailers")
  end

  # AC-1 — the post goes down for a moment: the email leaves at the next attempt.
  it "retries a network fault and sends at the next attempt" do
    post_fails_with(Errno::ECONNRESET.new)
    Alerting::AlertsMailer.triggered(notification).deliver_later

    run_next_attempt
    expect(notification.reload).to be_status_pending
    expect(enqueued_jobs.size).to eq(1)

    expect { run_next_attempt }.to change(ActionMailer::Base.deliveries, :size).by(1)
    expect(@attempts).to eq(2)
    expect(notification.reload).to be_status_sent
    # The retry sends to the same person: recipients and preferences are not touched.
    expect(ActionMailer::Base.deliveries.last.to).to eq([ account.email ])
  end

  # AC-3 — SES asks to slow down: the delivery is scheduled again by itself.
  it "schedules the delivery again when SES answers «too many requests»" do
    post_fails_with(ses_error(Aws::SESV2::Errors::TooManyRequestsException, 429))
    Alerting::AlertsMailer.triggered(notification).deliver_later

    expect { run_next_attempt }.not_to raise_error

    retry_job = enqueued_jobs.sole
    expect(retry_job["job_class"]).to eq(described_class.name)
    expect(retry_job["executions"]).to eq(1)
    expect(retry_job["scheduled_at"]).to be_present
    expect(notification.reload).to be_status_pending
  end

  it "retries an SES fault on its side and an SMTP server that says «try later»" do
    post_fails_with(ses_error(Aws::SESV2::Errors::InternalServiceErrorException, 500),
                    Net::SMTPServerBusy.new("421 try again later"))
    Alerting::AlertsMailer.triggered(notification).deliver_later

    3.times { run_next_attempt }

    expect(@attempts).to eq(3)
    expect(notification.reload).to be_status_sent
  end

  # AC-6 — an address the post refuses for good: one attempt, then the notification is failed.
  describe "definitive refusals" do
    [
      [ "SES", -> { ses_error(Aws::SESV2::Errors::MessageRejected, 400) } ],
      [ "SMTP", -> { Net::SMTPFatalError.new("550 mailbox unavailable") } ]
    ].each do |post, build_error|
      it "is not retried when #{post} rejects the address, and the notification is failed" do
        error = instance_exec(&build_error)
        post_fails_with(error)
        Alerting::AlertsMailer.triggered(notification).deliver_later

        expect { run_next_attempt }.to raise_error(error.class)

        expect(@attempts).to eq(1)
        expect(enqueued_jobs).to be_empty
        expect(notification.reload).to be_status_failed
      end
    end
  end

  it "gives up after the planned attempts and then closes the notification" do
    post_fails_with(*Array.new(ApplicationJob::MAX_ATTEMPTS) { Net::ReadTimeout.new })
    Alerting::AlertsMailer.triggered(notification).deliver_later

    (ApplicationJob::MAX_ATTEMPTS - 1).times { run_next_attempt }
    expect(notification.reload).to be_status_pending

    expect { run_next_attempt }.to raise_error(Net::ReadTimeout)
    expect(@attempts).to eq(ApplicationJob::MAX_ATTEMPTS)
    expect(notification.reload).to be_status_failed
  end

  # AC-2 / AC-5 — the alerts of a digest that could not be sent wait for the next digest.
  it "puts the alerts of a failed digest back in the next digest, none failed or lost" do
    rows = [ email_notification(digest_bucket: :daily), email_notification(digest_bucket: :daily) ]
    post_fails_with(Net::SMTPFatalError.new("554 transaction failed"))
    Notifications::DigestMailer.summary(account, organization, rows).deliver_later

    expect { run_next_attempt }.to raise_error(Net::SMTPFatalError)

    rows.each(&:reload)
    expect(rows).to all(be_status_queued)
    expect(rows.map(&:digest_bucket)).to all(eq("daily"))
    expect(rows.map(&:delivery_started_at)).to all(be_nil)
  end

  # Open point of the plan: a quiet-hours release has no digest to go back to, so it is failed.
  it "fails the alerts of a quiet-hours release that the post refused" do
    held = email_notification
    post_fails_with(Net::SMTPFatalError.new("550 mailbox unavailable"))
    Notifications::DigestMailer.summary(account, organization, [ held ]).deliver_later

    expect { run_next_attempt }.to raise_error(Net::SMTPFatalError)
    expect(held.reload).to be_status_failed
  end

  describe "races with the other closers" do
    it "leaves a notification already marked sent as it is" do
      post_fails_with(Net::SMTPFatalError.new("550 mailbox unavailable"))
      Alerting::AlertsMailer.triggered(notification).deliver_later
      notification.update_columns(status: Alerting::Notification.statuses[:sent])

      expect { run_next_attempt }.to raise_error(Net::SMTPFatalError)
      expect(notification.reload).to be_status_sent
    end

    it "leaves a notification now carried by another job as it is" do
      post_fails_with(Net::SMTPFatalError.new("550 mailbox unavailable"))
      Alerting::AlertsMailer.triggered(notification).deliver_later
      notification.update_columns(delivery_job_id: "newer-job")

      expect { run_next_attempt }.to raise_error(Net::SMTPFatalError)
      expect(notification.reload).to be_status_pending
    end
  end

  it "an email without notifications still fails loudly and touches nothing" do
    post_fails_with(Net::SMTPFatalError.new("550 mailbox unavailable"))
    Auth::PasswordsMailer.reset(account).deliver_later

    expect { run_next_attempt }.to raise_error(Net::SMTPFatalError)
    expect(notification.reload).to be_status_pending
  end
end
