# frozen_string_literal: true

# CYRA-1079 — the public demo's settings for one example, put back as they were afterwards.
module PublicDemoHelpers
  DEMO_SETTINGS = {
    "CLOSEYOURIT_PUBLIC_DEMO" => "true",
    "DEMO_ACCOUNT_EMAIL" => "visitor@example.com", "DEMO_ACCOUNT_PASSWORD" => "Look-only-1"
  }.freeze

  def with_demo_settings(overrides = {})
    settings = DEMO_SETTINGS.merge(overrides)
    previous = settings.keys.index_with { |key| ENV.fetch(key, nil) }
    settings.each { |key, value| value.nil? ? ENV.delete(key) : ENV.store(key, value) }
    yield
  ensure
    previous&.each { |key, value| value.nil? ? ENV.delete(key) : ENV.store(key, value) }
  end
end

RSpec.configure { |config| config.include PublicDemoHelpers }
