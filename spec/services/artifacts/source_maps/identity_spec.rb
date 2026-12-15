# frozen_string_literal: true

require "rails_helper"

RSpec.describe Artifacts::SourceMaps::Identity do
  it "canonicalizes URLs exactly as stored event paths without basename matching" do
    input = { "release" => " v1 ", "dist" => "", "generated_file" => "https://example.test/assets/app.js?v=private#fragment", "debug_id" => "A" * 32 }
    value = described_class.call(metadata: input, map: {})
    expect(value).to include(release: " v1 ", dist: nil, generated_file: "https://example.test/assets/app.js", debug_id: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
    scrubbed = Errors::Ingest::Scrub.call(payload: { "abs_path" => input.fetch("generated_file") })
    expect(value.fetch(:generated_file)).to eq(scrubbed.fetch("abs_path"))
  end

  # Typed placeholders identify the type without exposing the original value.
  it "keeps a home-folder path scrubbed exactly as error frames store it" do
    %w[file:///Users/mario/App.app/Contents/Resources/app/main.js /home/mario/app/dist/main.js].each do |path|
      value = described_class.call(metadata: { "release" => "v1", "generated_file" => path }, map: {})
      scrubbed = Errors::Ingest::Scrub.call(payload: { "abs_path" => path })

      expect(value.fetch(:generated_file)).not_to include("mario")
      expect(value.fetch(:generated_file)).to eq(scrubbed.fetch("abs_path"))
      expect(described_class.generated_file(scrubbed.fetch("abs_path"))).to eq(value.fetch(:generated_file))
    end
  end

  # Build the synthetic value at runtime and keep the URL valid.
  it "still rejects a generated file carrying a secret" do
    token = "ghp_" + "A" * 36
    path = "https://example.test/#{token}/app.js"
    expect { URI.parse(path) }.not_to raise_error
    expect(Errors::Ingest::Scrub.call(payload: path)).to include("[FILTERED:github_token]")

    expect { described_class.call(metadata: { "release" => "v1", "generated_file" => path }, map: {}) }
      .to raise_error(Artifacts::Rejected, "unsafe_generated_file")
  end

  it "rejects userinfo, blank releases and contradictory debug identifiers" do
    base = { "release" => "v1", "generated_file" => "https://example.test/app.js" }
    expect { described_class.call(metadata: base.merge("release" => " "), map: {}) }.to raise_error(Artifacts::Rejected)
    expect { described_class.call(metadata: base.merge("generated_file" => "https://user:secret@example.test/app.js"), map: {}) }.to raise_error(Artifacts::Rejected)
    expect { described_class.call(metadata: base.merge("debug_id" => "a" * 32), map: { "debug_id" => "b" * 32 }) }.to raise_error(Artifacts::Rejected)
  end
end
