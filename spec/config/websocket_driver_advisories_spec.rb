# frozen_string_literal: true

require "spec_helper"
require "bundler"

RSpec.describe "websocket-driver dependency" do
  it "resolves the patched version in the application lockfile" do
    root = File.expand_path("../..", __dir__)
    lockfile = Bundler::LockfileParser.new(File.read(File.join(root, "Gemfile.lock")))
    websocket_driver = lockfile.specs.find { |spec| spec.name == "websocket-driver" }

    expect(websocket_driver.version).to eq(Gem::Version.new("0.9.2"))
  end
end
