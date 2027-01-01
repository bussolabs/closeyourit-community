# frozen_string_literal: true

require "rails_helper"

# CYRA-599 — "it is not there" and "I could not look" are opposite answers: the first needs a person, the second
# another try. The error says which one it is.
RSpec.describe Github::Client, "errors" do
  let(:rsa) { OpenSSL::PKey::RSA.new(2048) }
  let(:installation_id) { 999 }
  let(:pull_request_url) { "https://api.github.test/repos/acme/api/pulls/7" }

  subject(:client) do
    described_class.new(app_id: "42", private_key: rsa.to_pem, base_url: "https://api.github.test")
  end

  before do
    Rails.cache.clear
    stub_request(:post, "https://api.github.test/app/installations/#{installation_id}/access_tokens")
      .to_return(status: 201, body: { token: "ghs_installtoken" }.to_json)
  end

  it "takes a 404 as an authoritative no: it needs a person, not another try" do
    stub_request(:get, pull_request_url).to_return(status: 404, body: "{}")

    expect { client.pull_request(installation_id, "acme/api", 7) }.to raise_error(Github::Client::Error) { |e|
      expect(e.code).to eq("R404-GITHUB-010")
      expect(e.status).to eq(:not_found)
      expect(e).not_to be_transient
    }
  end

  it "takes a 500 as a broken channel: worth another try" do
    stub_request(:get, pull_request_url).to_return(status: 500, body: "{}")

    expect { client.pull_request(installation_id, "acme/api", 7) }.to raise_error(Github::Client::Error) { |e|
      expect(e.code).to eq("R502-GITHUB-001")
      expect(e).to be_transient
    }
  end

  # GitHub uses 403 both for "no permission" and for "quota used up": only the headers tell them apart.
  it "takes a 403 without rate limit signals as an authoritative no" do
    stub_request(:get, pull_request_url)
      .to_return(status: 403, body: "{}", headers: { "x-ratelimit-remaining" => "4321" })

    expect { client.pull_request(installation_id, "acme/api", 7) }
      .to raise_error(Github::Client::Error) { |e| expect(e.code).to eq("R404-GITHUB-010") }
  end

  it "takes a 403 with the quota used up as a broken channel, and says how long to wait" do
    stub_request(:get, pull_request_url)
      .to_return(status: 403, body: "{}", headers: { "x-ratelimit-remaining" => "0",
                                                     "x-ratelimit-reset" => (Time.current.to_i + 90).to_s })

    expect { client.pull_request(installation_id, "acme/api", 7) }.to raise_error(Github::Client::Error) { |e|
      expect(e.code).to eq("R502-GITHUB-001")
      expect(e.retry_after).to be_within(5).of(90)
    }
  end

  it "keeps the seconds GitHub asked to wait on a 429" do
    stub_request(:get, pull_request_url).to_return(status: 429, body: "{}", headers: { "retry-after" => "42" })

    expect { client.pull_request(installation_id, "acme/api", 7) }
      .to raise_error(Github::Client::Error) { |e| expect(e.retry_after).to eq(42) }
  end

  it "still answers nil, not an error, to a reader that accepts an absence" do
    stub_request(:get, %r{/repos/acme/api/contents/}).to_return(status: 404, body: "{}")

    expect(client.repository_file(installation_id, "acme/api", "Gemfile", ref: "main")).to be_nil
  end

  # GraphQL answers 200 even when it fails: unread, a failure would look like an empty list.
  describe "a GraphQL answer" do
    def answer(body) = stub_request(:post, "https://api.github.test/graphql").to_return(status: 200, body: body.to_json)

    it "with errors is a broken channel, and keeps GitHub's words" do
      answer(errors: [ { message: "Something went wrong" } ])

      expect { client.review_threads(installation_id, "acme/api", 7) }.to raise_error(Github::Client::Error) { |e|
        expect(e.code).to eq("R502-GITHUB-001")
        expect(e).to be_transient
        expect(e.message).to include("Something went wrong")
      }
    end

    it "without data is a broken channel, not an empty list" do
      answer(data: nil)

      expect { client.review_threads(installation_id, "acme/api", 7) }
        .to raise_error(Github::Client::Error) { |e| expect(e.code).to eq("R502-GITHUB-001") }
    end

    it "is never asked for a repository name without an owner" do
      request = answer(data: nil)

      expect { client.review_threads(installation_id, "no-slash", 7) }.to raise_error(Github::Client::Error)
      expect(request).not_to have_been_requested
    end
  end
end
