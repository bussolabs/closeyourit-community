# frozen_string_literal: true

require "rails_helper"

# CYRA-1234 — expired or idle sessions go every night; a valid session is never closed.
RSpec.describe Jobs::PruneExpiredSessionsJob do
  around { |example| freeze_time { example.run } }

  it "removes expired and idle sessions and keeps the valid ones" do
    live = create(:session)
    expired = create(:session, :expired)
    idle = create(:session, :idle)

    described_class.perform_now

    expect(Accounts::Session.all).to contain_exactly(live)
    expect(Accounts::Session.where(id: [ expired.id, idle.id ])).to be_empty
  end

  it "runs every night on the batch lane" do
    recurring = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true)
    entry = recurring.fetch("production")["prune_expired_sessions"]

    expect(entry).to include("class" => described_class.name, "queue" => "batch")
  end
end
