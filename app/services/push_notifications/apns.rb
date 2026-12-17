# frozen_string_literal: true

module PushNotifications
  # Hands one message to Apple for one iPhone (CYRA-1137). Answers :sent, :gone (Apple no longer
  # knows the phone, the caller removes it) or :failed. Never raises and never logs the text or the
  # phone's token, which travels in the request path.
  class Apns
    HOSTS = { false => "api.push.apple.com", true => "api.sandbox.push.apple.com" }.freeze
    # Only answers about the phone itself: a wrong app identifier must not empty the registry.
    GONE_REASONS = %w[BadDeviceToken Unregistered].freeze
    # Apple refuses a token older than an hour and one renewed more often than every 20 minutes.
    TOKEN_TTL = 40.minutes
    @token_lock = Mutex.new

    class << self
      def configured? = Settings::Integrations.apns_configured?

      def call(device:, message:) = new(device: device, message: message).call

      def provider_token(now: Time.current)
        @token_lock.synchronize do
          identity = [ Settings::Integrations.value(:apns_key_id), Settings::Integrations.value(:apns_team_id) ]
          if @token.nil? || @token_identity != identity || @token_at < now - TOKEN_TTL
            @token = Jwt.sign(header: { alg: "ES256", kid: identity.first }, claims: { iss: identity.last, iat: now.to_i },
                              private_key: Settings::Integrations.value(:apns_private_key))
            @token_identity = identity
            @token_at = now
          end
          @token
        end
      end
    end

    def initialize(device:, message:)
      @device = device
      @message = message
    end

    def call
      return :failed unless self.class.configured?

      response = Http2Post.call(host: HOSTS.fetch(@device.sandbox), path: "/3/device/#{@device.token}",
                                headers: headers, body: @message.apns_payload.to_json)
      outcome(response)
    rescue StandardError => e
      Rails.logger.warn("[push_notifications] apns device_id=#{@device.id} error=#{e.class}")
      :failed
    end

    private

    def headers
      fields = { "authorization" => "bearer #{self.class.provider_token}",
                 "apns-topic" => Settings::Integrations.value(:apns_bundle_id),
                 "apns-push-type" => @message.silent? ? "background" : "alert",
                 "apns-priority" => @message.silent? ? "5" : "10",
                 "content-type" => "application/json" }
      fields["apns-collapse-id"] = @message.collapse_id if @message.collapse_id && !@message.silent?
      fields
    end

    def outcome(response)
      reason = reason_in(response.body)
      return :gone if GONE_REASONS.include?(reason) || response.status == 410
      return :sent if response.status == 200 || (response.status.nil? && reason.nil?)

      Rails.logger.warn("[push_notifications] apns device_id=#{@device.id} status=#{response.status} reason=#{reason}")
      :failed
    end

    def reason_in(body)
      body.present? ? JSON.parse(body)["reason"] : nil
    rescue JSON::ParserError
      nil
    end
  end
end
