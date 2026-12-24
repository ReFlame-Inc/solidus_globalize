# frozen_string_literal: true

require "uri"
require "capybara/selenium/driver_specializations/chrome_driver"

# Capybara 3.40 calls CDP Storage.clearDataForOrigin with origin: "*".
# Chrome 158+ rejects "*" with InvalidArgumentError ("* is not a valid URL"),
# which aborts Capybara.reset_sessions! before Capybara.use_default_driver runs.
module SolidusGlobalize
  module CapybaraChromeResetPatch
    def reset!
      return unless @browser

      origin = current_http_origin
      super
    rescue Selenium::WebDriver::Error::InvalidArgumentError => e
      raise unless e.message.include?("* is not a valid URL")

      delete_all_cookies
      if origin
        execute_cdp("Storage.clearDataForOrigin", origin: origin, storageTypes: storage_types_to_clear)
      end
    end

    private

    def current_http_origin
      url = current_url
      return nil if url.blank? || url.start_with?("about:", "data:")

      uri = URI.parse(url)
      return nil unless uri.scheme&.start_with?("http") && uri.host

      port = (uri.port && uri.port != uri.default_port) ? ":#{uri.port}" : ""
      "#{uri.scheme}://#{uri.host}#{port}"
    rescue Selenium::WebDriver::Error::WebDriverError, URI::InvalidURIError
      nil
    end
  end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(SolidusGlobalize::CapybaraChromeResetPatch)
