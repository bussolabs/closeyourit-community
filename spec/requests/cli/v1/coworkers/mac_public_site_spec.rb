# frozen_string_literal: true

require "rails_helper"

RSpec.describe "A Mac on a public site", type: :request do
  include_context "with a goal on a paired Mac"

  let(:settings) do
    { "COWORKERS_ENABLED" => "true", "COWORKERS_RUNTIME" => "remote", "COWORKERS_WORKER_TOKEN_SHA256" => "a" * 64,
      "COWORKERS_ORGANIZATION_ID" => organization.id, "COWORKERS_ACCOUNT_IDS" => account.id, "COWORKERS_MACS" => "true" }
  end
  let(:secure) { true }

  # The shared context prepares its records as a development site. From here on the site is a public one.
  before do
    settings.each { |name, value| stub_env(name, value) }
    allow(Rails.env).to receive_messages(local?: false, test?: false, development?: false)
    host! "www.example.com"
    https!(secure)
  end

  def stub_env(name, value)
    @stubbed ||= allow(ENV).to(receive(:fetch).and_call_original) && allow(ENV).to(receive(:[]).and_call_original)
    allow(ENV).to receive(:fetch).with(name, anything).and_return(value)
    allow(ENV).to receive(:[]).with(name).and_return(value)
  end

  it "serves the pages, the messages and the work of the Mac" do
    expect(request_mac(:workspace, {})["teams"].sole).to include("name" => "Clubbel")
    page = request_mac(:overview, {})
    request_mac(:say, { token: page.fetch("token"), body: "Hello" })
    expect(request_mac(:turn, { attempt_id: SecureRandom.uuid })["turn"]).to be_present
    expect(request_mac(:take, { attempt_id: SecureRandom.uuid })).to have_key("task")
  end

  it "stays closed until the site opens itself to Macs" do
    stub_env("COWORKERS_MACS", nil)
    request_mac(:workspace, {}, status: :not_found)
  end

  it "stays closed to people the site does not list" do
    stub_env("COWORKERS_ACCOUNT_IDS", SecureRandom.uuid)
    request_mac(:workspace, {}, status: :not_found)
  end

  context "without a secure connection" do
    let(:secure) { false }

    it("stays closed") { request_mac(:workspace, {}, status: :not_found) }
  end
end
