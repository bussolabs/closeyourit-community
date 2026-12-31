# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Puckies office", type: :request do
  let(:organization) { create(:organization) }
  let(:account) { create(:account).tap { |actor| create(:membership, organization:, account: actor, role: :owner) } }
  let(:path) { "/cli/v1/coworkers/office" }
  let(:headers) do
    issued = Accounts::ApiTokens::Issue.call(account:, organization:, name: "Office")
    { "Authorization" => "Bearer #{issued.value.fetch(:secret)}" }
  end

  before do
    host! "127.0.0.1"
    allow(Coworkers).to receive(:enabled?).and_return(true)
  end

  it "shares only visible Puckies, active rooms and published titles with the app" do
    puck = Coworkers::Puck.create!(account:, organization:, name: "First", instructions: "Review", preset: "researcher@4")
    puck.runs.create!(kind: "chat", input: "Private request", status: "running")
    Coworkers::Puck.create!(account: create(:account), organization:, name: "Hidden", instructions: "Review", watch_every_minutes: 15)
    page = create(:knowledge_page, :org_wide, organization:)
    create(:knowledge_page, :org_wide, :in_review, organization:)
    create(:knowledge_page, :org_wide)

    get path, headers: headers
    expect(response).to have_http_status(:ok)
    data = response.parsed_body.fetch("data")
    expect(data.fetch("puckies")).to contain_exactly("id" => puck.id, "name" => puck.name, "busy" => true)
    expect(data.fetch("rooms")).to eq([ "archive" ])
    expect(data.fetch("library")).to eq([ { "id" => page.id, "title" => page.title } ])
    expect(data.fetch("imports").keys).to include("coworker_office/scene", "coworker_office/controls", "coworker_office/menu", "three")
    expect(data.fetch("stylesheet")).to eq(ApplicationController.helpers.asset_path("office.css"))
    expect(data.fetch("labels").values_at("search", "no_results")).to all(be_present)
    expect(data.fetch("imports").values).to all(start_with("/assets/"))
    expect(data.fetch("labels").fetch("lamp")).to be_present
    expect(response.body).not_to include("Private request")
  end

  it "does not deliver any page titles without Puckies" do
    create(:knowledge_page, :org_wide, organization:)
    get path, headers: headers
    expect(response.parsed_body.fetch("data")).to include("puckies" => [], "library" => [], "rooms" => [])
  end

  it "requires a valid app sign-in and the Coworkers feature" do
    get path
    expect(response).to have_http_status(:unauthorized)
    allow(Coworkers).to receive(:enabled?).and_return(false)
    get path, headers: headers
    expect(response).to have_http_status(:not_found)
  end
end
