# frozen_string_literal: true

require "active_support"
require "active_support/core_ext/hash/keys"
require "active_support/core_ext/object/blank"
require_relative "../../../../app/services/application_service"
require_relative "../../../../app/services/vulnerabilities/osv/fixed_version"

RSpec.describe Vulnerabilities::Osv::FixedVersion do
  def affected_for(name, ecosystem: "RubyGems", events:)
    [ { "package" => { "name" => name, "ecosystem" => ecosystem },
        "ranges" => [ { "events" => events } ] } ]
  end

  it "returns the fix for the installed version" do
    affected = affected_for("actionpack", events: [ { "introduced" => "7.0.0" }, { "fixed" => "7.0.8.1" } ])

    result = described_class.call(affected: affected, ecosystem: "RubyGems",
                                  name: "actionpack", version: "7.0.0")
    expect(result).to eq("7.0.8.1")
  end

  it "uses the fix that closes the matching interval" do
    affected = affected_for("rails", events: [
                              { "introduced" => "6.0.0" }, { "fixed" => "6.1.7.6" },
                              { "introduced" => "7.0.0" }, { "fixed" => "7.0.8.1" }
                            ])

    result = described_class.call(affected: affected, ecosystem: "RubyGems", name: "rails",
                                  version: "6.0.1")
    expect(result).to eq("6.1.7.6")
  end

  it "ignores fixes for other packages" do
    affected = affected_for("actionpack", events: [ { "fixed" => "7.0.8.1" } ]) +
               affected_for("rails", events: [ { "fixed" => "9.9.9" } ])

    result = described_class.call(affected: affected, ecosystem: "RubyGems",
                                  name: "actionpack", version: "7.0.0")
    expect(result).to eq("7.0.8.1")
  end

  it "matches the package ecosystem" do
    affected = affected_for("http", ecosystem: "npm", events: [ { "fixed" => "1.0.0" } ])

    result = described_class.call(affected: affected, ecosystem: "Pub", name: "http", version: "0.13.0")
    expect(result).to be_nil
  end

  it "returns nil for an open interval without a fix" do
    affected = affected_for("foo", events: [ { "introduced" => "0" } ])

    expect(described_class.call(affected: affected, ecosystem: "RubyGems", name: "foo", version: "1.0"))
      .to be_nil
  end

  it "handles missing and empty entries" do
    expect(described_class.call(affected: nil, ecosystem: "RubyGems", name: "foo", version: "1.0")).to be_nil
    expect(described_class.call(affected: [], ecosystem: "RubyGems", name: "foo", version: "1.0")).to be_nil
  end

  it "compares Go pseudo-versions" do
    affected = affected_for("mod", ecosystem: "Go",
                            events: [ { "fixed" => "0.0.0-20220715151400-c0bba94af5f8" } ])

    result = described_class.call(affected: affected, ecosystem: "Go", name: "mod",
                                  version: "0.0.0-20210101000000-aaaaaaaaaaaa")
    expect(result).to eq("0.0.0-20220715151400-c0bba94af5f8")
  end

  it "accepts symbol keys after JSON conversion" do
    affected = [ { package: { name: "rails", ecosystem: "RubyGems" },
                   ranges: [ { events: [ { fixed: "7.0.8.1" } ] } ] } ]

    expect(described_class.call(affected: affected, ecosystem: "RubyGems", name: "rails", version: "7.0.0"))
      .to eq("7.0.8.1")
  end

  describe "separate release lines" do
    def recommendation(version, events)
      affected = events.flat_map { |range| affected_for("vue-i18n", ecosystem: "npm", events: range) }
      described_class.call(affected:, ecosystem: "npm", name: "vue-i18n", version:)
    end

    # GHSA-mp7h-j8pr-w35w has separate entries for stable and preview releases.
    let(:ranges) do
      [
        [ { "introduced" => "7.0.0" } ],
        [ { "introduced" => "9.0.0" }, { "fixed" => "11.4.14" } ],
        [ { "introduced" => "12.0.0-alpha.1" }, { "fixed" => "12.0.0-alpha.5" } ]
      ]
    end

    it "does not recommend an unrelated alpha or a downgrade" do
      %w[8.0.0 11.4.14 11.4.19 11.4.25 12.0.0-alpha.5 12.0.0].each do |version|
        expect(recommendation(version, ranges)).to be_nil, version
      end
    end

    it "includes the introduction and excludes the fix on each release line" do
      expect(recommendation("9.0.0", ranges)).to eq("11.4.14")
      expect(recommendation("11.4.13", ranges)).to eq("11.4.14")
      expect(recommendation("12.0.0-alpha.1", ranges)).to eq("12.0.0-alpha.5")
      expect(recommendation("12.0.0-alpha.4", ranges)).to eq("12.0.0-alpha.5")
    end

    it "makes no recommendation when the installed version cannot be ordered" do
      expect(recommendation(nil, ranges)).to be_nil
      expect(recommendation("unversioned", ranges)).to be_nil
    end

    it "respects the exclusive limit before the next release line" do
      events = [ { "introduced" => "0" }, { "limit" => "2.0.0" },
                 { "introduced" => "3.0.0" }, { "fixed" => "3.0.1" } ]
      expect(recommendation("2.0.0", [ events ])).to be_nil
      expect(recommendation("3.0.0", [ events ])).to eq("3.0.1")
    end

    it "does not cross a gap between intervals in a single range" do
      expect(recommendation("11.4.25", [ ranges.flatten ])).to be_nil
    end

    it "accepts the zero introduction and ignores closed intervals without a fix" do
      events = [ { "introduced" => "0" }, { "last_affected" => "2.0.0" },
                 { "introduced" => "3.0.0" }, { "fixed" => "3.0.1" } ]
      expect(recommendation("1.0.0", [ events ])).to be_nil
      expect(recommendation("0.1.0", [ [ { "introduced" => "0" }, { "fixed" => "1.0.0" } ] ])).to eq("1.0.0")
    end
  end
end
