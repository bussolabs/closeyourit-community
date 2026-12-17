# frozen_string_literal: true

require "rails_helper"

RSpec.describe Projects::IngestLimitNotifyJob do
  it "notifies for the project and day it was given" do
    project = create(:project)
    allow(Projects::IngestLimit::Notify).to receive(:call)

    described_class.perform_now(project.id, "2026-12-16")

    expect(Projects::IngestLimit::Notify).to have_received(:call).with(project:, day: Date.new(2026, 12, 16))
  end

  it "does nothing when the project is gone" do
    allow(Projects::IngestLimit::Notify).to receive(:call)

    described_class.perform_now(SecureRandom.uuid, "2026-12-16")

    expect(Projects::IngestLimit::Notify).not_to have_received(:call)
  end
end
