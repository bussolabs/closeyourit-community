# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Slack settings", :js, type: :system do
  let(:god) { create(:account, god: true) }

  before do
    enable_two_factor!(god)
    visit login_path
    fill_test "login-email", with: god.email
    fill_test "login-password", with: "Secret123!"
    click_on_test "login-submit"
    complete_two_factor_ui(god)
    expect(page).to have_css("#main-content")
  end

  after { page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride") }

  [ 390, 1400 ].each do |width|
    it "keeps Slack fields usable and write-only at #{width}px" do
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width:, height: 950, deviceScaleFactor: 1, mobile: width == 390)
      visit valhalla_integrations_path
      expect_test "integrations-slack"
      expect(page.evaluate_script("window.innerWidth")).to eq(width)
      value = SecureRandom.hex
      fill_test "integration-slack-bot-token", with: value
      click_on_test "integrations-submit"
      expect_test "integration-source-slack_bot_token-valhalla"
      expect(find("[data-test='integration-slack-bot-token']").value).to be_empty
      expect(page.html).not_to include(value)
      overflow = page.evaluate_script("document.documentElement.scrollWidth - window.innerWidth")
      expect(overflow).to be <= 2
    end
  end
end
