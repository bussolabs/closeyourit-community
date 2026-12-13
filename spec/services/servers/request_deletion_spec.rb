# frozen_string_literal: true

require "rails_helper"

# CYRA-1398 — the fast half of deleting a server: mark, stop the probe, queue the cleanup.
RSpec.describe Servers::RequestDeletion do
  let(:host) { create(:server_host, :up) }

  it "marks and revokes the server, withdraws its credentials and queues the cleanup" do
    token = create(:server_host_token, host:)
    create(:server_sample, host:)

    freeze_time do
      expect { described_class.call(host:) }
        .to have_enqueued_job(Servers::DeleteHostJob).with(host.id)
        .and not_change(Servers::Sample, :count)

      expect(host.reload.deletion_requested_at).to eq(Time.current)
      expect(host.revoked_at).to eq(Time.current)
    end
    expect(token.reload.revoked?).to be(true)
    expect(Servers::Host.kept).not_to include(host)
    expect(Servers::Host.active).not_to include(host)
  end

  it "closes a pending re-enrollment window, so no new probe can take the server over" do
    host.update!(reenrollment_requested_at: Time.current)

    described_class.call(host:)

    expect(host.reload.reenrollment_open?).to be(false)
  end

  it "keeps the first instant when asked twice" do
    described_class.call(host:)
    first = host.reload.deletion_requested_at

    travel 1.minute do
      described_class.call(host: Servers::Host.find(host.id))
    end

    expect(host.reload.deletion_requested_at).to eq(first)
  end

  it "marks a server whose saved settings no longer pass validation" do
    host.update_columns(groups: [ "x" * 100 ])

    described_class.call(host:)

    expect(host.reload.deletion_requested?).to be(true)
  end
end
