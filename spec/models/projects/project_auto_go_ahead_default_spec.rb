# frozen_string_literal: true

require "rails_helper"

# CYRA-1383 — the automatic go-ahead is born on: a new project needs no person to switch it on.
RSpec.describe Projects::Project do
  it "is born with the automatic go-ahead on" do
    expect(described_class.new.auto_go_ahead_enabled).to be(true)
  end
end
