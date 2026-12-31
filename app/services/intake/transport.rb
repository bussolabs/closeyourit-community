# frozen_string_literal: true

require "net/http"

module Intake
  class Transport
    class Error < StandardError; end

    def self.request(url, query: {}, form: nil, json: nil, bearer: nil)
      uri = URI(url)
      uri.query = URI.encode_www_form(query) if query.any?
      http = Net::HTTP.new(uri.host, 443)
      http.use_ssl = true
      request = (form || json ? Net::HTTP::Post : Net::HTTP::Get).new(uri.request_uri)
      request.set_form_data(form) if form
      if json
        request["Content-Type"] = "application/json"
        request.body = json.to_json
      end
      request["Authorization"] = "Bearer #{bearer}" if bearer
      response = BoundedHttp.request(http, request, max_bytes: 3.megabytes, timeout: 15)
      raise Error unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(response.body)
    rescue *Coworkers::Mcp::NETWORK_ERRORS, JSON::ParserError, Timeout::Error
      raise Error, "Source unavailable", cause: nil
    end
  end
end
