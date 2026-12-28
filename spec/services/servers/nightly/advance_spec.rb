# frozen_string_literal: true

require "rails_helper"

RSpec.describe Servers::Nightly::Advance do
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:organization) { create(:organization) }
  let(:night) { Time.zone.local(2026, 12, 29, 1, 5) }

  before { travel_to(night) } # first, so the servers are created with a fresh report

  let!(:first) { nightly_host("apps-2") }
  let!(:second) { nightly_host("ci-runner-1") }

  def nightly_host(name, **attributes)
    create(:server_host, :up, organization:, name:, nightly_updates: true, services_failed: 0, **attributes)
  end

  def advance = described_class.call(organization:)

  def report_in(*hosts) = hosts.each { |host| host.update!(last_push_at: Time.current, last_seen_at: Time.current) }

  def finish(host, status: :succeeded)
    host.actions.last.update!(status:, finished_at: Time.current)
  end

  def settle(host)
    finish(host)
    travel 16.minutes
    report_in(first, second)
    advance
  end

  it "is off on a new server" do
    expect(create(:server_host).nightly_updates).to be(false)
  end

  it "starts the security updates on the first server only" do
    advance

    expect(first.actions.pluck(:kind)).to eq([ "apply_security_updates" ])
    expect(second.actions).to be_empty
    expect(first.nightly_runs.sole).to be_status_running
  end

  it "does nothing outside the night" do
    travel_to(night.change(hour: 12))
    report_in(first, second)

    expect { advance }.not_to change(Servers::Action, :count)
  end

  it "keeps the second server waiting while the first one is working or settling" do
    advance
    travel 5.minutes
    report_in(first, second)
    advance
    finish(first)
    travel 10.minutes
    report_in(first, second)
    advance

    expect(first.nightly_runs.sole).to be_status_running
    expect(second.actions).to be_empty
  end

  it "moves to the second server when the first one is well, then stops for the night" do
    advance
    settle(first)
    expect(first.nightly_runs.sole).to be_status_succeeded

    advance
    expect(second.actions.count).to eq(1)

    settle(second)
    expect(second.nightly_runs.sole).to be_status_succeeded
    expect { advance }.not_to change(Servers::Action, :count)
  end

  it "judges a server after the night is over when it started in time" do
    travel_to(night.change(hour: 4, min: 55))
    report_in(first, second)
    advance
    settle(first)

    expect(first.nightly_runs.sole).to be_status_succeeded
    expect(second.actions).to be_empty
  end

  it "stops the night and alerts when a service is down after the updates" do
    advance
    first.update!(services_failed: 2)

    expect { settle(first) }.to have_enqueued_job(Alerting::EvaluateJob)
      .with(hash_including(event_type: "server_nightly_updates_stopped", subject_id: first.id))
    expect(first.nightly_runs.sole).to have_attributes(status: "stopped", reason: "services_failed", reason_count: 2)
    expect { advance }.not_to change(Servers::Action, :count)
  end

  it "stops when the server has not reported since the updates" do
    advance
    finish(first)
    travel 16.minutes
    first.update!(last_seen_at: 20.minutes.ago)
    advance

    expect(first.nightly_runs.sole).to have_attributes(status: "stopped", reason: "host_unreachable")
  end

  { failed: "updates_failed", expired: "updates_unfinished", interrupted: "updates_unfinished",
    cancelled: "updates_unfinished" }.each do |status, reason|
    it "stops when the action ends as #{status}" do
      advance
      finish(first, status:)
      advance

      expect(first.nightly_runs.sole).to have_attributes(status: "stopped", reason:)
      expect(second.actions).to be_empty
    end
  end

  it "updates nothing and alerts when a watched site is already down" do
    create(:uptime_monitor, :down, project: create(:project, organization:))

    expect { advance }.to have_enqueued_job(Alerting::EvaluateJob)
      .with(hash_including(event_type: "server_nightly_updates_stopped"))
    expect(Servers::Action.count).to eq(0)
    expect(first.nightly_runs.sole).to have_attributes(status: "stopped", reason: "sites_down", action: nil)
  end

  it "ignores switched off monitors and the sites of another organization" do
    create(:uptime_monitor, :down, :paused, project: create(:project, organization:))
    create(:uptime_monitor, :down)
    advance

    expect(first.actions.count).to eq(1)
  end

  it "stops before starting when containers are missing" do
    first.update!(container_outage: { "names" => %w[web job] })
    advance

    expect(first.nightly_runs.sole).to have_attributes(status: "stopped", reason: "containers_down", reason_count: 2)
  end

  it "does not count a failed service the server is told to ignore" do
    first.update!(services_failed: 1, failed_services: [ "noisy.service" ], ignored_service_patterns: [ "noisy" ])
    advance

    expect(first.actions.count).to eq(1)
  end

  it "never touches servers that are not chosen, paused, revoked or hosting a database" do
    first.update!(nightly_updates: false)
    second.update!(database_snapshot: { "databases" => [ { "name" => "app" } ] })
    nightly_host("paused").update!(status: :paused)
    nightly_host("revoked", revoked_at: Time.current)

    expect { advance }.not_to change(Servers::Action, :count)
    expect(Servers::NightlyRun.count).to eq(0)
  end

  it "waits when someone already started an action on the server" do
    create(:server_action, host: first, organization:, kind: "reboot")

    expect { advance }.not_to change(Servers::NightlyRun, :count)
  end

  it "starts again the next night after a stop" do
    create(:server_nightly_run, :stopped, host: first, organization:, night: Date.yesterday)
    advance

    expect(first.actions.count).to eq(1)
  end
end
