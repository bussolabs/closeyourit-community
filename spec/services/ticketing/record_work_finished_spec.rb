# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ticketing::RecordWorkFinished do
  include ActiveJob::TestHelper

  let(:ticket) { create(:ticket) }

  it "writes the timeline row and starts the notice to the followers" do
    expect { described_class.call(ticket: ticket, via: "release_observed") }
      .to change { ticket.events.where(action: "work_finished").count }.by(1)
      .and have_enqueued_job(Ticketing::NotifyJob)

    expect(ticket.events.find_by(action: "work_finished").data).to eq("via" => "release_observed")
  end

  it "sends nothing when the closing transaction rolls back" do
    expect do
      ApplicationRecord.transaction do
        described_class.call(ticket: ticket, via: "marked_released")
        raise ActiveRecord::Rollback
      end
    end.not_to have_enqueued_job(Ticketing::NotifyJob)

    expect(ticket.events.where(action: "work_finished")).not_to exist
  end
end
