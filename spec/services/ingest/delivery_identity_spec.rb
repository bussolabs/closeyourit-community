# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ingest::DeliveryIdentity do
  let(:project) { build_stubbed(:project) }

  def stamp(items, delivery_id: "gw-req-1", format: :uuid, key: "event_id")
    described_class.stamp(items, key:, format:, delivery_id:, project:)
  end

  it "assigns a stable ID for each position" do
    first = stamp([ {}, {} ]).map { |item| item["event_id"] }
    again = stamp([ {}, {} ]).map { |item| item["event_id"] }

    expect(again).to eq(first)
    expect(first.uniq.size).to eq(2)
  end

  it "isolates projects and deliveries" do
    base = stamp([ {} ]).first["event_id"]
    other_request = stamp([ {} ], delivery_id: "gw-req-2").first["event_id"]
    other_project = described_class.derive(delivery_id: "gw-req-1", project: build_stubbed(:project), index: 0, format: :uuid)

    expect([ base, other_request, other_project ].uniq.size).to eq(3)
  end

  it "uses the expected identifier format" do
    expect(stamp([ {} ]).first["event_id"]).to match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)
    expect(stamp([ {} ], format: :hex).first["event_id"]).to match(Crashes::EVENT_ID)
  end

  it "preserves client IDs and non-object positions" do
    items = stamp([ { "event_id" => "client" }, "junk", {} ])
    derived = described_class.derive(delivery_id: "gw-req-1", project:, index: 2, format: :uuid)

    expect(items).to eq([ { "event_id" => "client" }, "junk", { "event_id" => derived } ])
  end

  it "leaves data alone without a delivery ID" do
    expect(stamp([ {} ], delivery_id: nil)).to eq([ {} ])
  end
end
