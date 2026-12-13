# frozen_string_literal: true

require "rails_helper"

# CYRA-1398 — a cleanup that failed for good must not leave a hidden server with its history for ever.
RSpec.describe Servers::ResumeDeletionsJob, type: :job do
  it "only queues, so it runs in the checks lane" do
    expect(described_class.new.queue_name).to eq("maintenance")
  end

  it "queues again the cleanup of a deletion asked long ago, not a fresh one nor a kept server" do
    stuck = create(:server_host, :revoked, deletion_requested_at: 2.hours.ago)
    fresh = create(:server_host, :revoked, deletion_requested_at: 5.minutes.ago)
    create(:server_host)

    expect { described_class.perform_now }
      .to have_enqueued_job(Servers::DeleteHostJob).with(stuck.id).exactly(:once)
    expect(Servers::DeleteHostJob).not_to have_been_enqueued.with(fresh.id)
  end

  it "is scheduled every hour" do
    tasks = YAML.safe_load(ERB.new(Rails.root.join("config/recurring.yml").read).result, aliases: true)
    task = tasks.fetch("production").values.find { |entry| entry["class"] == described_class.name }

    expect(task).to include("queue" => "maintenance")
    expect(Fugit.parse(task.fetch("schedule")).rough_frequency).to eq(3600)
  end
end
