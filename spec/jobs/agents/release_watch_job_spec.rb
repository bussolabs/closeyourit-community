# frozen_string_literal: true

require "rails_helper"

# CYRA-1196 — the per-minute round over the releases still watched for new production errors.
RSpec.describe Agents::ReleaseWatchJob do
  it "runs the watch over the open releases" do
    allow(Agents::Workflows::ReleaseWatch).to receive(:call).and_return(Result.ok(0))

    described_class.perform_now

    expect(Agents::Workflows::ReleaseWatch).to have_received(:call)
  end

  it "is scheduled every minute on the maintenance lane" do
    schedule = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true)
    entry = schedule.values.filter_map { |jobs| jobs.is_a?(Hash) && jobs["watch_agent_releases_for_new_errors"] }.first

    expect(entry).to include("class" => "Agents::ReleaseWatchJob", "queue" => "maintenance", "schedule" => "every minute")
  end
end
