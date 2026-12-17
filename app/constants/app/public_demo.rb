# frozen_string_literal: true

module App
  # The public demo (CYRA-1079): an install that shows English sample data to visitors who share one
  # account, named by DEMO_ACCOUNT_EMAIL, and may only look. Operations in docs/public-demo.md.
  module PublicDemo
    module_function

    # The fictional organization verified before taking or reopening a demo snapshot.
    ORGANIZATION_SLUG = "example-company"

    def enabled? = ENV["CLOSEYOURIT_PUBLIC_DEMO"] == "true"

    def visitor_email = ENV["DEMO_ACCOUNT_EMAIL"].to_s.strip.downcase
    def visitor_password = ENV["DEMO_ACCOUNT_PASSWORD"].to_s
  end
end
