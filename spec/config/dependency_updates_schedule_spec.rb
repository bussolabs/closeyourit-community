# frozen_string_literal: true

require "spec_helper"
require "yaml"

# CYRA-1467: every push to main made Dependabot rebase its open pull requests, and each rebase ran the whole
# suite again on the only runners the releases use.
RSpec.describe "Dependency updates stay out of the way of releases" do
  updates = YAML.safe_load_file(File.expand_path("../../.github/dependabot.yml", __dir__)).fetch("updates")

  updates.each do |update|
    context "with #{update.fetch('package-ecosystem')}" do
      it "does not rebase open pull requests on every push" do
        expect(update["rebase-strategy"]).to eq("disabled")
      end

      it "opens them at night" do
        expect(update.fetch("schedule")).to include("time" => "03:00", "timezone" => "Europe/Rome")
      end
    end
  end
end
