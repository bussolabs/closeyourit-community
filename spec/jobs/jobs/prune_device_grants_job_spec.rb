# frozen_string_literal: true

require "rails_helper"

# CYRA-1201 — le concessioni device-flow scadute da più di un giorno si potano, in ogni stato; quelle
# vive o scadute da poco restano, e il token già consegnato non si tocca.
RSpec.describe Jobs::PruneDeviceGrantsJob do
  let(:retention) { Accounts::Constants::DEVICE_GRANT_RETENTION }

  around { |example| freeze_time { example.run } }

  it "pota le scadute oltre la retention e tiene le valide e quelle scadute da poco" do
    live = create(:device_grant, expires_at: 10.minutes.from_now)
    approved = create(:device_grant, :approved, expires_at: 10.minutes.from_now)
    just_expired = create(:device_grant, :expired, expires_at: 1.minute.ago)
    inside = create(:device_grant, :expired, expires_at: retention.ago + 1.second)
    at_boundary = create(:device_grant, :expired, expires_at: retention.ago)
    old_pending = create(:device_grant, expires_at: (retention + 1.hour).ago)
    old_denied = create(:device_grant, :denied, expires_at: (retention + 1.hour).ago)

    described_class.perform_now

    expect(Accounts::DeviceGrant.all).to contain_exactly(live, approved, just_expired, inside)
    expect(Accounts::DeviceGrant.where(id: [ at_boundary.id, old_pending.id, old_denied.id ])).to be_empty
  end

  it "una concessione consegnata e scaduta se ne va, il token che ha emesso resta valido" do
    token = create(:api_token)
    fulfilled = create(:device_grant, status: :fulfilled, api_token: token,
                                      account: token.account, organization: token.organization,
                                      expires_at: (retention + 1.day).ago)

    described_class.perform_now

    expect(Accounts::DeviceGrant.exists?(fulfilled.id)).to be(false)
    expect(Accounts::ApiToken.active.find(token.id)).to have_attributes(revoked_at: nil)
  end

  it "gira ogni notte sulla corsia dei lavori lunghi" do
    recurring = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true)
    entry = recurring.fetch("production")["prune_device_grants"]

    expect(entry).to include("class" => described_class.name, "queue" => "batch")
  end
end
