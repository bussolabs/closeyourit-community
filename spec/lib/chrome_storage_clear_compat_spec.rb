# frozen_string_literal: true

require "rails_helper"

RSpec.describe ChromeStorageClearCompat do
  let(:driver_class) do
    Class.new do
      attr_reader :calls

      def initialize = @calls = []

      def reset = execute_cdp("Storage.clearDataForOrigin", origin: "*", storageTypes: "cookies,local_storage")

      private

      def execute_cdp(cmd, params = {})
        @calls << [ cmd, params ]
        raise Selenium::WebDriver::Error::InvalidArgumentError, "invalid argument: * is not a valid URL" if params[:origin] == "*"
      end
    end.prepend(described_class)
  end

  it "clears the cookies and the storage of the test server when Chrome rejects the wildcard origin" do
    server = instance_double(Capybara::Server, base_url: "http://127.0.0.1:4567")
    allow(Capybara.current_session).to receive(:server).and_return(server)
    driver = driver_class.new

    driver.reset

    expect(driver.calls.drop(1)).to eq([
      [ "Network.clearBrowserCookies", {} ],
      [ "Storage.clearDataForOrigin", { origin: "http://127.0.0.1:4567", storageTypes: "cookies,local_storage" } ]
    ])
  end

  it "lets any other invalid argument through" do
    rejected = Class.new(driver_class) do
      private

      def execute_cdp(_cmd, _params = {})
        raise Selenium::WebDriver::Error::InvalidArgumentError, "invalid argument: something else"
      end
    end.prepend(described_class)

    expect { rejected.new.reset }.to raise_error(Selenium::WebDriver::Error::InvalidArgumentError, /something else/)
  end
end
