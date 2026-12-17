# frozen_string_literal: true

require "net/http"

module PushNotifications
  # Hands one message to Google for one Android phone (CYRA-1137), with the HTTP v1 API and the
  # service account saved as FCM_SERVICE_ACCOUNT. Answers :sent, :gone or :failed like Apns: short
  # timeouts, no retry, never raises, never logs the text or the token.
  class Fcm
    SCOPE = "https://www.googleapis.com/auth/firebase.messaging"
    TOKEN_URI = "https://oauth2.googleapis.com/token"
    SEND_HOST = "https://fcm.googleapis.com"
    OPEN_TIMEOUT = 3
    READ_TIMEOUT = 5
    # Only the answer that is about the phone itself: a wrong project must not empty the registry.
    GONE_CODES = %w[UNREGISTERED].freeze
    @token_lock = Mutex.new

    class << self
      def configured? = account.values_at("project_id", "client_email", "private_key").all?(&:present?)

      def call(device:, message:) = new(device: device, message: message).call

      def account
        parsed = JSON.parse(Settings::Integrations.value(:fcm_service_account).to_s)
        parsed.is_a?(Hash) ? parsed : {}
      rescue JSON::ParserError
        {}
      end

      # Google's access token lasts an hour: one per process, renewed five minutes before it ends.
      def access_token(now: Time.current)
        @token_lock.synchronize do
          @token = nil if @token_email != account["client_email"]
          @token, @token_until = fetch_token(now) if @token.nil? || @token_until <= now
          @token_email = account["client_email"]
          @token
        end
      end

      def post(url, body, headers)
        uri = URI.parse(url)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = true
        http.open_timeout = OPEN_TIMEOUT
        http.read_timeout = READ_TIMEOUT
        request = Net::HTTP::Post.new(uri.request_uri, headers)
        request.body = body
        http.request(request)
      end

      private

      def fetch_token(now)
        assertion = Jwt.sign(header: { alg: "RS256", typ: "JWT" }, private_key: account["private_key"],
                             claims: { iss: account["client_email"], scope: SCOPE, aud: TOKEN_URI,
                                       iat: now.to_i, exp: (now + 1.hour).to_i })
        response = post(TOKEN_URI, URI.encode_www_form(grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: assertion),
                        "Content-Type" => "application/x-www-form-urlencoded")
        raise Http2Post::Error, "token HTTP #{response.code}" unless response.code.to_i == 200

        parsed = JSON.parse(response.body)
        [ parsed.fetch("access_token"), now + parsed.fetch("expires_in").to_i.seconds - 5.minutes ]
      end
    end

    def initialize(device:, message:)
      @device = device
      @message = message
    end

    def call
      return :failed unless self.class.configured?

      response = self.class.post("#{SEND_HOST}/v1/projects/#{self.class.account["project_id"]}/messages:send",
                                 @message.fcm_message(@device.token).to_json,
                                 "Authorization" => "Bearer #{self.class.access_token}", "Content-Type" => "application/json")
      outcome(response)
    rescue StandardError => e
      Rails.logger.warn("[push_notifications] fcm device_id=#{@device.id} error=#{e.class}")
      :failed
    end

    private

    def outcome(response)
      return :sent if response.code.to_i == 200
      return :gone if gone?(response.body)

      Rails.logger.warn("[push_notifications] fcm device_id=#{@device.id} status=#{response.code}")
      :failed
    end

    def gone?(body)
      Array(JSON.parse(body.to_s).dig("error", "details")).any? { |detail| GONE_CODES.include?(detail["errorCode"]) }
    rescue JSON::ParserError, TypeError, NoMethodError
      false
    end
  end
end
