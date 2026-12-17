# frozen_string_literal: true

require "rails_helper"

RSpec.describe Errors::PruneStaleGroupsJob, type: :job do
  def group(**attrs) = create(:error_group, last_seen_at: 91.days.ago, **attrs)

  it "deletes an error with no events left, last seen more than 90 days ago" do
    stale = group

    described_class.perform_now

    expect(Errors::Group.exists?(stale.id)).to be(false)
  end

  it "keeps an error seen within the last 90 days" do
    recent = group(last_seen_at: 89.days.ago)

    described_class.perform_now

    expect(Errors::Group.exists?(recent.id)).to be(true)
  end

  it "keeps an error that still has events" do
    kept = group
    create(:error_event, group: kept, project: kept.project, created_at: 91.days.ago)

    described_class.perform_now

    expect(Errors::Group.exists?(kept.id)).to be(true)
  end

  it "keeps an error linked to a ticket" do
    linked = group(ticket: create(:ticket))

    described_class.perform_now

    expect(Errors::Group.exists?(linked.id)).to be(true)
  end

  it "keeps an ignored error, so it does not come back as new" do
    ignored = group(status: :ignored)

    described_class.perform_now

    expect(Errors::Group.exists?(ignored.id)).to be(true)
  end
end
