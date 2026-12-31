# frozen_string_literal: true

require "rails_helper"

RSpec.describe Intake::Oauth do
  let(:membership) { create(:membership) }
  let(:callback) { "https://closeyour.it/callback" }
  let(:configured) { { google_intake_client_id: "client", google_intake_client_secret: "hidden" } }

  before { allow(Settings::Integrations).to receive(:value) { |name| configured[name] } }

  def query(url) = URI.decode_www_form(URI(url).query).to_h

  it "asks Google only for read access and binds the flow to the member" do
    flow, url = described_class.new("gmail").start(callback, membership)
    expect(url).to start_with("https://accounts.google.com/")
    expect(query(url)).to include("scope" => "https://www.googleapis.com/auth/gmail.readonly", "client_id" => "client",
                                  "state" => flow["state"], "code_challenge_method" => "S256", "access_type" => "offline")
    expect(url).not_to include(flow["verifier"])
    expect(flow).to include("membership" => membership.id, "provider" => "gmail", "callback" => callback)
  end

  it "registers with Plaud and limits the token to its own server" do
    register = stub_request(:post, "https://mcp.plaud.ai/register")
               .with(body: hash_including("redirect_uris" => [ callback ])).to_return(body: { client_id: "registered" }.to_json)
    flow, url = described_class.new("plaud").start(callback, membership)
    expect(register).to have_been_requested
    expect(flow["client"]).to eq("registered")
    expect(query(url)).to include("resource" => "https://mcp.plaud.ai/mcp", "client_id" => "registered")
    expect(query(url)).not_to have_key("scope")
  end

  it "refuses unknown providers and a Google app that is not fully configured" do
    expect { described_class.new("external") }.to raise_error(ArgumentError)
    configured.delete(:google_intake_client_secret)
    expect { described_class.new("gmail").start(callback, membership) }.to raise_error(Intake::Transport::Error)
    configured.clear
    expect { described_class.new("calendar").start(callback, membership) }.to raise_error(Intake::Transport::Error)
  end

  it "exchanges the code with the saved verifier for each provider" do
    flow = { "client" => "client", "verifier" => "proof", "callback" => callback }
    google = stub_request(:post, "https://oauth2.googleapis.com/token")
             .with(body: hash_including("code" => "code", "code_verifier" => "proof", "client_secret" => "hidden"))
             .to_return(body: { access_token: "a", refresh_token: "r", expires_in: 60 }.to_json)
    plaud = stub_request(:post, "https://mcp.plaud.ai/token")
            .with { |request| request.body.include?("resource=") && request.body.exclude?("client_secret") }
            .to_return(body: { access_token: "p" }.to_json)
    freeze_time do
      expect(described_class.new("gmail").finish(flow, "code"))
        .to eq("client" => "client", "access_token" => "a", "refresh_token" => "r", "expires" => Time.current.to_i + 60)
      expect(described_class.new("plaud").finish(flow, "code"))
        .to eq("client" => "client", "access_token" => "p", "expires" => Time.current.to_i + 3600)
    end
    expect(google).to have_been_requested
    expect(plaud).to have_been_requested
  end

  describe "#access" do
    let(:source) { PersonalActionSource.create!(membership:, provider: "gmail", authorization: saved.to_json) }
    let(:saved) { { client: "client", access_token: "old", refresh_token: "keep", expires: } }
    let(:expires) { 1.hour.ago.to_i }

    def refresh(&) = stub_request(:post, "https://oauth2.googleapis.com/token").to_return(&)

    context "when the token is still valid" do
      let(:expires) { 1.hour.from_now.to_i }

      it "uses it without a request" do
        expect(described_class.new("gmail").access(source)).to eq("old")
      end
    end

    it "renews an expired token and keeps the renewal token Google does not repeat" do
      refresh { { body: { access_token: "new" }.to_json } }
      expect(described_class.new("gmail").access(source)).to eq("new")
      expect(source.reload.credentials).to include("access_token" => "new", "refresh_token" => "keep")
    end

    it "never overwrites a reconnect that happened during the renewal" do
      source
      refresh do
        PersonalActionSource.find(source.id).update!(authorization: { access_token: "reconnected" }.to_json)
        { body: { access_token: "late" }.to_json }
      end
      expect { described_class.new("gmail").access(source) }.to raise_error(Intake::Transport::Error)
      expect(source.reload.credentials).to eq("access_token" => "reconnected")
    end
  end
end
