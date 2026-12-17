# frozen_string_literal: true

require "rails_helper"

# CYRA-1438 — which stable tag already carries a ticket's work, read on GitHub.
RSpec.describe Ticketing::StableRelease do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let!(:repository) { create(:github_repository, project:, full_name: "bussolabs/app") }
  let(:ticket) { create(:ticket, organization:, project:) }
  let(:client) { instance_double(Github::Client) }

  def stub_github(tags:, commits:)
    allow(client).to receive_messages(tags:, commits:)
  end

  it "returns the highest stable tag and the commit that names the ticket" do
    stub_github(tags: %w[v1.2.0 v1.10.0 v1.11.0-beta.1 v1.9.9],
                commits: [ { "sha" => "a" * 40, "message" => "Other work (#{ticket.code}0)" },
                           { "sha" => "b" * 40, "message" => "Fix the thing (#{ticket.code})" } ])

    expect(described_class.call(ticket:, client:)).to eq("tag" => "v1.10.0", "sha" => "b" * 40)
    expect(client).to have_received(:commits)
      .with(repository.github_installation_id, "bussolabs/app", ref: "v1.10.0", since: ticket.created_at)
  end

  it "is nil when no commit in the tag names the ticket" do
    stub_github(tags: %w[v1.0.0], commits: [ { "sha" => "a" * 40, "message" => "Unrelated" } ])

    expect(described_class.call(ticket:, client:)).to be_nil
  end

  it "is nil without a stable tag" do
    stub_github(tags: %w[v1.0.0-beta.2], commits: [])

    expect(described_class.call(ticket:, client:)).to be_nil
  end

  it "is nil when the project has no repository" do
    repository.destroy!

    expect(described_class.call(ticket: ticket.reload, client:)).to be_nil
  end

  it "is nil when GitHub fails" do
    allow(client).to receive(:tags).and_raise(Github::Client::Error.new("down", code: "github_down"))

    expect(described_class.call(ticket:, client:)).to be_nil
  end
end
