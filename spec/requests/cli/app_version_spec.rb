# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Client version policy", type: :request do
  it "returns an explicit absence of minimum without sign-in or a session cookie" do
    get "/cli/app/version"

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq("data" => { "minimum" => nil })
    expect(response.headers["Set-Cookie"]).to be_nil
    expect(response.headers["Cache-Control"]).to include("no-store")
  end

  it "supports independent iPhone and Mac versions" do
    stub_const("#{Cli::AppVersionsController.name}::MINIMUM", { ios: "1.10.0", macos: "1.2.0" }.freeze)
    get "/cli/app/version"

    expect(response.parsed_body.dig("data", "minimum")).to eq("ios" => "1.10.0", "macos" => "1.2.0")
  end

  it "can remove only one platform minimum" do
    stub_const("#{Cli::AppVersionsController.name}::MINIMUM", { ios: nil, macos: "1.2.0" }.freeze)
    get "/cli/app/version"

    expect(response.parsed_body.dig("data", "minimum")).to eq("ios" => nil, "macos" => "1.2.0")
  end

  it "does not turn a malformed release policy into a new block or an explicit reset" do
    [ { ios: "1.0.0" }, { ios: "1.0.0-beta.1", macos: nil }, { ios: nil, macos: 1 } ].each do |minimum|
      stub_const("#{Cli::AppVersionsController.name}::MINIMUM", minimum)
      get "/cli/app/version"

      expect(response).to have_http_status(:service_unavailable)
    end
  end
end
