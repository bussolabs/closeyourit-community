# frozen_string_literal: true

require "aws-sdk-sns"

module Ses
  class Notifications
    TOPIC = /\Aarn:aws:sns:eu-central-1:\d{12}:[a-zA-Z0-9_-]{1,256}\z/
    CERTIFICATE = %r{\Ahttps://sns\.eu-central-1\.amazonaws\.com/SimpleNotificationService-[a-zA-Z0-9_.-]+\z}
    NETWORK_ERRORS = [ IOError, SocketError, Timeout::Error, SystemCallError ].freeze
    UUID = /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/i
    OUTCOMES = %w[Delivery Bounce Complaint Reject DeliveryDelay].freeze
    REASONS = %w[Suppressed OnAccountSuppressionList OnTenantSuppressionList NoEmail MailboxFull
                 MessageTooLarge ContentRejected AttachmentRejected General].freeze

    class << self
      def enabled?
        TOPIC.match?(ENV["SES_EVENTS_TOPIC_ARN"])
      end

      def receive(body)
        notification = JSON.parse(body)
        return :forbidden unless allowed?(notification)
        return :forbidden unless Aws::SNS::MessageVerifier.new.authenticate!(body)

        record(notification)
        :no_content
      rescue Aws::SNS::MessageVerifier::VerificationError => error
        # The SDK wraps transport failures. SNS retries a 503 but drops a 403.
        NETWORK_ERRORS.any? { error.cause.is_a?(it) } ? :service_unavailable : :forbidden
      rescue OpenSSL::OpenSSLError
        :forbidden
      rescue JSON::ParserError, KeyError, TypeError, ArgumentError
        :bad_request
      rescue *NETWORK_ERRORS
        :service_unavailable
      end

      private

      def allowed?(data)
        return false unless data.is_a?(Hash) && enabled? && data["TopicArn"] == ENV["SES_EVENTS_TOPIC_ARN"]
        return false unless data["Type"] == "Notification" && data["SignatureVersion"] == "2"
        return false unless %w[Timestamp MessageId Message Signature SigningCertURL].all? { data[it].is_a?(String) && !data[it].empty? }
        return false if data.key?("SigningCertUrl") || !CERTIFICATE.match?(data["SigningCertURL"])
        return false unless UUID.match?(data["MessageId"])

        Time.iso8601(data["Timestamp"]).between?(30.days.ago, 5.minutes.from_now)
      rescue ArgumentError
        false
      end

      def record(notification)
        event = JSON.parse(notification.fetch("Message"))
        raise ArgumentError unless event.is_a?(Hash)

        outcome = event["eventType"] || event["notificationType"]
        return unless OUTCOMES.include?(outcome)

        mail = event.fetch("mail")
        raise ArgumentError unless mail.is_a?(Hash)
        return unless mail["source"] == "noreply@notifications.closeyour.it"

        message_id = mail.fetch("messageId")
        raise ArgumentError unless message_id.is_a?(String) && message_id.match?(/\A[A-Za-z0-9_-]{1,128}\z/)

        detail = event.fetch(outcome.downcase_first)
        raise ArgumentError unless detail.is_a?(Hash)

        occurred_at = Time.iso8601(detail["timestamp"] || notification.fetch("Timestamp"))
        reason = detail["bounceSubType"] if outcome == "Bounce"
        # Deduplicate at the database boundary even if two SNS retries run concurrently.
        Event.insert_all([ { notification_id: notification.fetch("MessageId"), message_id:, outcome:, occurred_at:,
                             reason: REASONS.include?(reason) ? reason : nil } ], unique_by: :notification_id)
      end
    end
  end
end
