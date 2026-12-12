# frozen_string_literal: true

require "capybara/selenium/driver"
require "capybara/selenium/driver_specializations/chrome_driver"

# Chrome 159 rejects `Storage.clearDataForOrigin` with the wildcard origin Capybara 3.40 sends on every
# session reset ("* is not a valid URL"), and every JS system spec fails in its teardown. The same clear
# is sent for the one origin these specs use, the Capybara server; cookies are cleared browser-wide.
module ChromeStorageClearCompat
  WILDCARD_REJECTED = "is not a valid URL"

  private

  def execute_cdp(cmd, params = {})
    super
  rescue Selenium::WebDriver::Error::InvalidArgumentError => e
    raise unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*" && e.message.include?(WILDCARD_REJECTED)

    super("Network.clearBrowserCookies")
    origin = Capybara.current_session.server&.base_url
    super(cmd, params.merge(origin:)) if origin
  end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeStorageClearCompat)
