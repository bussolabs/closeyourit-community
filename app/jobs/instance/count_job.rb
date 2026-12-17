# frozen_string_literal: true

require "net/http"

module Instance
  class CountJob < ApplicationJob
    queue_as :maintenance

    def perform
      Count.call do |body|
        uri = URI("https://app.closeyour.it/community/counts")
        Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 5, write_timeout: 3) do |http|
          response = http.post(uri.path, JSON.generate(body), "Content-Type" => "application/json")
          Rails.logger.warn("Community count unavailable") unless response.is_a?(Net::HTTPSuccess)
        end
      end
    rescue IOError, SystemCallError, Timeout::Error, SocketError, OpenSSL::SSL::SSLError
      Rails.logger.warn("Community count unavailable")
    end
  end
end
