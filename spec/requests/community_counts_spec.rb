# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Community installation counts", type: :request do
  let(:endpoint) { "/community/counts" }
  let(:payload) { { installation: SecureRandom.uuid, version: "v0.287.0" } }

  around do |example|
    keys = %w[CLOSEYOURIT_SELF_HOSTED CLOSEYOURIT_COMMUNITY_COUNT APP_GIT_TAG]
    previous = keys.index_with { |key| ENV[key] }
    ENV["CLOSEYOURIT_SELF_HOSTED"] = "false"
    ENV.delete("CLOSEYOURIT_COMMUNITY_COUNT")
    ENV["APP_GIT_TAG"] = "v0.287.0"
    example.run
  ensure
    previous.each { |key, value| ENV[key] = value }
  end

  it "counts each installation once under its latest version over seven days" do
    travel_to(8.days.ago) { post endpoint, params: payload.merge(installation: SecureRandom.uuid), as: :json }
    post endpoint, params: payload, as: :json
    expect(response).to have_http_status(:no_content)
    post endpoint, params: payload.merge(version: "v0.288.0"), as: :json
    post endpoint, params: payload.merge(installation: SecureRandom.uuid), as: :json
    expect(CommunityCount.active_versions).to eq("v0.288.0" => 1, "v0.287.0" => 1)
    expect(CommunityCount.count).to eq(3)
    expect(CommunityCount.pluck(:fingerprint)).not_to include(payload.fetch(:installation))
  end

  it "rejects other fields, invalid numbers and free text" do
    [ { name: "extra" }, { version: "private" }, { installation: "invalid" }, { installation: [] } ].each do |extra|
      post endpoint, params: payload.merge(extra), as: :json
      expect(response).to have_http_status(:bad_request)
    end
    expect(CommunityCount.count).to eq(0)
  end

  it "never receives counts on a community installation" do
    ENV["CLOSEYOURIT_SELF_HOSTED"] = "true"
    post endpoint, params: payload, as: :json
    expect(response).to have_http_status(:not_found)
  end
end
