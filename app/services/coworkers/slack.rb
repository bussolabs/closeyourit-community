require "net/http"

module Coworkers
  # The Slack app of the Puckies (CYRA-1019): signature check, replies in threads and thread history.
  # Alert channels post and edit their messages through it too (CYRA-1156).
  # Credentials come from the CYRA vault: SLACK_SIGNING_SECRET and SLACK_BOT_TOKEN.
  module Slack
    API = "https://slack.com/api/".freeze
    MAX_AGE = 5.minutes
    LINK_PURPOSE = "coworkers-slack-link".freeze

    def self.signing_secret = ENV["SLACK_SIGNING_SECRET"].to_s
    def self.bot_token = ENV["SLACK_BOT_TOKEN"].to_s
    def self.configured? = signing_secret.present? && bot_token.present?

    # Slack signs "v0:<timestamp>:<body>" with the app's signing secret; old timestamps are replays.
    def self.verified?(timestamp:, signature:, body:, now: Time.current)
      return false if signing_secret.blank? || timestamp.to_s !~ /\A\d+\z/
      return false if (now.to_i - timestamp.to_i).abs > MAX_AGE

      expected = "v0=" + OpenSSL::HMAC.hexdigest("SHA256", signing_secret, "v0:#{timestamp}:#{body}")
      ActiveSupport::SecurityUtils.secure_compare(expected, signature.to_s)
    end

    # A short-lived code the person pastes to the bot: it ties their Slack user to this account.
    def self.link_code(account:, organization:)
      Rails.application.message_verifier(LINK_PURPOSE).generate([ account.id, organization.id ], expires_in: 15.minutes)
    end

    def self.read_link_code(code)
      Rails.application.message_verifier(LINK_PURPOSE).verified(code.to_s.strip)
    end

    def self.post(channel:, thread_ts:, text:)
      call("chat.postMessage", channel: channel, thread_ts: thread_ts, text: text.to_s.first(3900))
    end

    # A message with blocks (buttons included); Slack's answer carries the "ts" that locates it. CYRA-1156
    # A queued alert passes its delivery id as message metadata, the same on every attempt. CYRA-1227
    def self.post_blocks(channel:, text:, blocks:, delivery_id: nil)
      metadata = { event_type: "closeyourit_alert", event_payload: { delivery_id: delivery_id } } if delivery_id.present?
      call("chat.postMessage", channel: channel, text: text.to_s.first(3000), blocks: blocks, metadata: metadata)
    end

    def self.update(channel:, ts:, text:, blocks:)
      call("chat.update", channel: channel, ts: ts, text: text.to_s.first(3000), blocks: blocks)
    end

    # Seen only by the person who clicked: refusals never reach the whole channel.
    def self.post_ephemeral(channel:, user:, text:)
      call("chat.postEphemeral", channel: channel, user: user, text: text.to_s.first(3000))
    end

    # Before CYRA-1204 the thread was pasted into the saved request after this line: older runs still carry it.
    LEGACY_THREAD = "\n\nSlack thread:\n".freeze

    # The thread a mention lives in, so the Puck reads the discussion it was called into. The message that
    # called it is left out. The thread is untrusted when someone else wrote in it or Slack did not return
    # all of it: then nothing the Puck proposes applies by itself (CYRA-1204).
    def self.thread(channel:, thread_ts:, user:, skip_ts:)
      data = call("conversations.replies", channel: channel, ts: thread_ts, limit: 20)
      return { "text" => "", "untrusted" => true } unless data.is_a?(Hash) && data["ok"] && data["messages"].is_a?(Array)

      people = data["messages"].select { |message| message["bot_id"].nil? && message["ts"] != skip_ts }
      others = people.any? { |message| message["user"] != user }
      { "text" => people.map { |message| message["text"] }.join("\n").last(4000), "untrusted" => others || data["has_more"] == true }
    end

    def self.call(method, body)
      return nil unless configured?

      uri = URI.join(API, method)
      request = Net::HTTP::Post.new(uri, "Content-Type" => "application/json; charset=utf-8", "Authorization" => "Bearer #{bot_token}")
      request.body = body.compact.to_json
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 5) { |http| http.request(request) }
      JSON.parse(response.body)
    rescue StandardError => e
      Rails.logger.warn("[coworkers.slack] #{method} failed: #{e.class}")
      nil
    end
  end
end
