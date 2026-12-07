# frozen_string_literal: true

require "spec_helper"
require "uri"
require_relative "../../app/lib/self_check"

RSpec.describe SelfCheck do
  let(:hosts) { %w[app.closeyour.it www.closeyour.it] }

  it "sends only exact https targets on the site's own names to the configured address" do
    expect(described_class.address(URI("https://app.closeyour.it/up"), hosts:, target: "192.168.100.9")).to eq("192.168.100.9")
    %w[
      http://app.closeyour.it/up https://app.closeyour.it:8443/up https://user@app.closeyour.it/up
      https://evil.closeyour.it/up https://app.closeyour.it.evil.test/up https://closeyourit.test/up
      https://192.168.100.9/up
    ].each do |url|
      expect(described_class.address(URI(url), hosts:, target: "192.168.100.9")).to be_nil
    end
  end

  it "never exempts without a configured IP or without the list of names" do
    uri = URI("https://app.closeyour.it/up")
    expect(described_class.address(uri, hosts:, target: nil)).to be_nil
    expect(described_class.address(uri, hosts:, target: "proxy.internal")).to be_nil
    expect(described_class.address(uri, hosts: nil, target: "192.168.100.9")).to be_nil
    expect(described_class.address(uri, hosts: [], target: "192.168.100.9")).to be_nil
  end
end
