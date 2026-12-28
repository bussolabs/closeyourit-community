# frozen_string_literal: true

require "rails_helper"

RSpec.describe Servers::NightlyUpdatesJob do
  it "advances the organizations with a chosen server or a run still open, once each" do
    chosen = create(:server_host, nightly_updates: true)
    create(:server_host, nightly_updates: true, organization: chosen.organization)
    open_run = create(:server_nightly_run)
    create(:server_host)
    seen = []
    allow(Servers::Nightly::Advance).to receive(:call) { |organization:| seen << organization.id }

    described_class.perform_now

    expect(seen).to contain_exactly(chosen.organization_id, open_run.organization_id)
  end
end
