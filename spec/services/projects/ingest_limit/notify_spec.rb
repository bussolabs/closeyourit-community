# frozen_string_literal: true

require "rails_helper"

RSpec.describe Projects::IngestLimit::Notify do
  include ActiveJob::TestHelper

  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:, name: "Shop") }
  let(:day) { Date.new(2026, 12, 16) }

  def member!(role)
    create(:account).tap { |account| create(:membership, account:, organization:, role:) }
  end

  def notified?(account)
    Alerting::Notification.where(account:, event_type: :ingest_limit_reached, subject: project, via: :in_app).exists?
  end

  it "notifies the owners and the admins of the organization" do
    owner = member!(:owner)
    admin = member!(:admin)

    described_class.call(project:, day:)

    expect(notified?(owner)).to be(true)
    expect(notified?(admin)).to be(true)
  end

  it "leaves out plain members" do
    member = member!(:member)

    described_class.call(project:, day:)

    expect(notified?(member)).to be(false)
  end

  it "says which project went over and links to its settings" do
    member!(:owner)

    described_class.call(project:, day:)

    notification = Alerting::Notification.find_by!(event_type: :ingest_limit_reached, via: :in_app)
    expect(notification.title).to include("Shop")
    expect(notification.url).to include("/settings")
  end

  it "sends one notice per project and day" do
    owner = member!(:owner)

    2.times { described_class.call(project:, day:) }
    described_class.call(project:, day: day + 1)

    expect(Alerting::Notification.where(account: owner, event_type: :ingest_limit_reached, via: :in_app).count).to eq(2)
  end
end
