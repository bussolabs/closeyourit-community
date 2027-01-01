# frozen_string_literal: true

require "rails_helper"

# CYRA-1135 — the files a pull request changes, page by page, up to a cap.
RSpec.describe Github::Client, "files changed by a pull request" do
  let(:rsa) { OpenSSL::PKey::RSA.new(2048) }
  let(:installation_id) { 999 }

  subject(:client) do
    described_class.new(app_id: "42", private_key: rsa.to_pem, base_url: "https://api.github.test")
  end

  before do
    Rails.cache.clear
    stub_request(:post, "https://api.github.test/app/installations/#{installation_id}/access_tokens")
      .to_return(status: 201, body: { token: "ghs_installtoken" }.to_json)
  end

  def page(count, from: 0) = Array.new(count) { |i| { filename: "file_#{from + i}.rb", patch: "@@ -0,0 +1 @@\n+x" } }.to_json

  it "reads one page when it is not full" do
    stub_request(:get, files_url).with(query: { per_page: 100, page: 1 }).to_return(status: 200, body: page(3))

    result = client.pull_request_files(installation_id, "acme/api", 7, max_files: 100)

    expect(result[:files].size).to eq(3)
    expect(result[:truncated]).to be(false)
  end

  it "stops at the cap and says the list is cut" do
    stub_request(:get, files_url).with(query: { per_page: 100, page: 1 }).to_return(status: 200, body: page(100))
    stub_request(:get, files_url).with(query: { per_page: 100, page: 2 }).to_return(status: 200, body: page(5, from: 100))

    result = client.pull_request_files(installation_id, "acme/api", 7, max_files: 100)

    expect(result[:files].size).to eq(100)
    expect(result[:truncated]).to be(true)
  end

  it "uses the same errors as the other reads" do
    stub_request(:get, files_url).with(query: { per_page: 100, page: 1 }).to_return(status: 502, body: "{}")

    expect { client.pull_request_files(installation_id, "acme/api", 7, max_files: 100) }
      .to raise_error(Github::Client::Error) { |e| expect(e.code).to eq("R502-GITHUB-001") }
  end

  it "follows the pages until a short one" do
    stub_request(:get, files_url).with(query: { per_page: 100, page: 1 }).to_return(status: 200, body: page(100))
    stub_request(:get, files_url).with(query: { per_page: 100, page: 2 }).to_return(status: 200, body: page(3, from: 100))

    result = client.pull_request_files(installation_id, "acme/api", 7, max_files: 300)

    expect(result[:files].size).to eq(103)
    expect(result[:truncated]).to be(false)
  end

  it "raises an authoritative not found for a missing pull request" do
    stub_request(:get, files_url).with(query: { per_page: 100, page: 1 }).to_return(status: 404, body: "{}")

    expect { client.pull_request_files(installation_id, "acme/api", 7, max_files: 100) }
      .to raise_error(Github::Client::Error) { |error| expect(error.status).to eq(:not_found) }
  end

  def files_url = "https://api.github.test/repos/acme/api/pulls/7/files"
end
