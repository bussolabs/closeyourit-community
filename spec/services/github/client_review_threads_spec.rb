# frozen_string_literal: true

require "rails_helper"

# CYRA-1136 — reading the review threads of a pull request, and resolving one.
RSpec.describe Github::Client, "review threads" do
  let(:rsa) { OpenSSL::PKey::RSA.new(2048) }
  let(:installation_id) { 999 }
  let(:graphql) { "https://api.github.test/graphql" }

  subject(:client) { described_class.new(app_id: "42", private_key: rsa.to_pem, base_url: "https://api.github.test") }

  before do
    Rails.cache.clear
    stub_request(:post, "https://api.github.test/app/installations/#{installation_id}/access_tokens")
      .to_return(status: 201, body: { token: "ghs_installtoken" }.to_json)
  end

  def thread_node(id, **overrides)
    { id:, isResolved: false, isOutdated: false, path: "app/a.rb", line: 12, originalLine: 10,
      comments: { nodes: [ { body: "Rename this", url: "https://github.com/x/pull/1#r1", author: { login: "alice" } } ] } }
      .merge(overrides)
  end

  def page(nodes, next_cursor: nil)
    { data: { repository: { pullRequest: { reviewThreads: {
      pageInfo: { hasNextPage: next_cursor.present?, endCursor: next_cursor }, nodes:
    } } } } }.to_json
  end

  it "reads file, line, author, text and state of every thread" do
    stub_request(:post, graphql).to_return(status: 200, body: page([ thread_node("T1"), thread_node("T2", isResolved: true) ]))

    threads = client.review_threads(installation_id, "acme/api", 7)

    expect(threads.first).to eq(id: "T1", path: "app/a.rb", line: 12, resolved: false, outdated: false,
                                author: "alice", body: "Rename this", url: "https://github.com/x/pull/1#r1")
    expect(threads.last[:resolved]).to be(true)
  end

  it "keeps the original line of an outdated thread, which has no current line" do
    stub_request(:post, graphql).to_return(status: 200, body: page([ thread_node("T1", line: nil, isOutdated: true) ]))

    thread = client.review_threads(installation_id, "acme/api", 7).first

    expect(thread).to include(line: 10, outdated: true)
  end

  it "follows the pages" do
    stub_request(:post, graphql)
      .to_return({ status: 200, body: page([ thread_node("T1") ], next_cursor: "c1") },
                 { status: 200, body: page([ thread_node("T2") ]) })

    expect(client.review_threads(installation_id, "acme/api", 7).pluck(:id)).to eq(%w[T1 T2])
  end

  it "treats an answer without data as a broken channel, never as no threads" do
    stub_request(:post, graphql).to_return(status: 200, body: { errors: [ { message: "boom" } ] }.to_json)

    expect { client.review_threads(installation_id, "acme/api", 7) }
      .to raise_error(Github::Client::Error) { |e| expect(e).to be_transient }
  end

  it "says the pull request is missing as an authoritative not found" do
    stub_request(:post, graphql).to_return(status: 200, body: { data: { repository: { pullRequest: nil } } }.to_json)

    expect { client.review_threads(installation_id, "acme/api", 7) }
      .to raise_error(Github::Client::Error) { |e| expect(e.status).to eq(:not_found) }
  end

  it "resolves a thread" do
    request = stub_request(:post, graphql)
              .with { |req| JSON.parse(req.body).dig("variables", "threadId") == "T1" }
              .to_return(status: 200, body: { data: { resolveReviewThread: { thread: { id: "T1", isResolved: true } } } }.to_json)

    expect(client.resolve_review_thread(installation_id, "T1")).to be(true)
    expect(request).to have_been_requested
  end

  it "does not report success for a different thread" do
    stub_request(:post, graphql)
      .to_return(status: 200, body: { data: { resolveReviewThread: { thread: { id: "T2", isResolved: true } } } }.to_json)

    expect(client.resolve_review_thread(installation_id, "T1")).to be(false)
  end

  it "reports an incomplete listing rather than hiding later discussions" do
    stub_request(:post, graphql).to_return(status: 200, body: page([ thread_node("T1") ], next_cursor: "stuck"))

    expect { client.review_threads(installation_id, "acme/api", 7) }.to raise_error(Github::Client::Error)
  end
end
