# frozen_string_literal: true

require "rails_helper"

# CYRA-1135 — the changes of the ticket's pull request, line by line, for its Changes tab.
RSpec.describe Github::PullRequestChanges do
  let(:project) { create(:project) }
  let(:repository) { create(:github_repository, project:, full_name: "acme/api") }
  let(:pull_request) { create(:github_pull_request, repository:, number: 7, head_sha: "d" * 40) }
  let(:client) { instance_double(Github::Client) }
  let(:patch) { "@@ -1,3 +1,4 @@\n line one\n-old two\n+new two\n+new three\n line four\n\\ No newline at end of file" }

  def listing(files, truncated: false) = { files:, truncated: }

  it "numbers the lines of the new and of the old file" do
    allow(client).to receive(:pull_request_files)
      .and_return(listing([ { "filename" => "app/a.rb", "status" => "modified", "additions" => 2, "deletions" => 1, "patch" => patch } ]))

    lines = described_class.call(pull_request:, client:).value.files.first.lines

    expect(lines.map(&:kind)).to eq(%w[hunk ctx del add add ctx])
    expect(lines.map(&:new_number)).to eq([ nil, 1, nil, 2, 3, 4 ])
    expect(lines.map(&:old_number)).to eq([ nil, 1, 2, nil, nil, 3 ])
  end

  it "reads the pull request of its own repository, no further than the file cap" do
    allow(client).to receive(:pull_request_files).and_return(listing([]))

    described_class.call(pull_request:, client:)

    expect(client).to have_received(:pull_request_files)
      .with(repository.github_installation_id, "acme/api", 7, max_files: described_class::MAX_FILES)
  end

  context "with a real cache" do
    before do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      allow(client).to receive(:pull_request_files).and_return(listing([]))
    end

    it "asks GitHub once per code version" do
      2.times { described_class.call(pull_request:, client:) }
      expect(client).to have_received(:pull_request_files).once

      pull_request.update!(head_sha: "e" * 40)
      described_class.call(pull_request:, client:)
      expect(client).to have_received(:pull_request_files).twice
    end

    # Without the code version a kept answer could never be told from an old one.
    it "asks every time while the code version is unknown" do
      pull_request.update!(head_sha: nil)

      2.times { expect(described_class.call(pull_request:, client:)).to be_ok }

      expect(client).to have_received(:pull_request_files).twice
    end
  end

  it "stops at the line cap and says so" do
    big = "@@ -0,0 +1,#{described_class::MAX_LINES} @@\n" + Array.new(described_class::MAX_LINES) { |i| "+line #{i}" }.join("\n")
    allow(client).to receive(:pull_request_files).and_return(listing([
      { "filename" => "big.txt", "status" => "added", "additions" => described_class::MAX_LINES, "deletions" => 0, "patch" => big },
      { "filename" => "small.rb", "status" => "added", "additions" => 1, "deletions" => 0, "patch" => "@@ -0,0 +1 @@\n+x" }
    ]))

    changes = described_class.call(pull_request:, client:).value

    expect(changes.truncated).to be(true)
    expect(changes.files.first.omitted).to be(true)
    expect(changes.files.last.lines.size).to eq(2)
  end

  it "keeps a file without patch (binary or too large) as omitted" do
    allow(client).to receive(:pull_request_files)
      .and_return(listing([ { "filename" => "logo.png", "status" => "added", "additions" => 0, "deletions" => 0 } ], truncated: true))

    changes = described_class.call(pull_request:, client:).value

    expect(changes.files.first.omitted).to be(true)
    expect(changes.truncated).to be(true)
  end

  it "turns a GitHub failure into an error to show, not an exception" do
    allow(client).to receive(:pull_request_files).and_raise(Github::Client::Error.new("down", code: "R502-GITHUB-001"))

    result = described_class.call(pull_request:, client:)

    expect(result).to be_err
    expect(result.error.code).to eq("R502-GITHUB-001")
  end
end
