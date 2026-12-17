require "net/http"

module Coworkers
  # The Slack app of the Puckies (CYRA-1019): signature check, replies in threads and thread history.
  # Alert channels post and edit messages (CYRA-1156); ticket shortcuts use private replies and signed choices (CYRA-1157).
  # Valhalla overrides server credentials per field: SLACK_SIGNING_SECRET and SLACK_BOT_TOKEN; SLACK_USER_TOKEN is optional (thread_history).
  module Slack
    API = "https://slack.com/api/".freeze
    MAX_AGE = 5.minutes
    LINK_PURPOSE = "coworkers-slack-link".freeze
    TICKET_PURPOSE = "coworkers-slack-ticket".freeze

    def self.signing_secret = Settings::Integrations.value(:slack_signing_secret).to_s
    def self.bot_token = Settings::Integrations.value(:slack_bot_token).to_s
    def self.user_token = Settings::Integrations.value(:slack_user_token).to_s
    def self.configured? = signing_secret.present? && bot_token.present?

    # Slack signs "v0:<timestamp>:<body>" with the app's signing secret; old timestamps are replays.
    def self.verified?(timestamp:, signature:, body:, now: Time.current)
      secret = signing_secret
      return false if secret.blank? || timestamp.to_s !~ /\A\d+\z/
      return false if (now.to_i - timestamp.to_i).abs > MAX_AGE

      expected = "v0=" + OpenSSL::HMAC.hexdigest("SHA256", secret, "v0:#{timestamp}:#{body}")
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

    # Whether the whole company can already read the conversation: a public channel not shared with other
    # companies. "private": a private channel of the company, never a direct message or a shared channel.
    # Any other answer, or none, is the strict case. "error" names what Slack refused (CYRA-1157).
    def self.conversation(channel:)
      data = call("conversations.info", channel: channel)
      return { "public" => false, "private" => false, "error" => data&.dig("error") || "unreachable" } unless data.is_a?(Hash) && data["ok"]

      info = data["channel"].is_a?(Hash) ? data["channel"] : {}
      company = company_channel?(info)
      { "public" => company && info["is_channel"] == true && info["is_private"] == false,
        "private" => company && (info["is_channel"] == true || info["is_group"] == true) && info["is_private"] == true,
        "member" => info["is_member"] == true }
    end

    # A channel of this company alone: not a direct message, not shared with other companies.
    def self.company_channel?(info)
      shared = info["is_ext_shared"] || info["is_pending_ext_shared"] || (info["is_shared"] && !info["is_org_shared"])
      !info["is_im"] && !info["is_mpim"] && !shared
    end

    # Every message of a thread, oldest first, page after page: Slack may return fewer messages than asked.
    # "complete" is false when a later page failed or the thread goes past `pages`; "error" is set only when
    # not even the first page could be read (CYRA-1157).
    # The bot token reads with channels:history and groups:history. Should Slack refuse that kind of token for the
    # thread (not_allowed_token_type), the optional user token reads it instead, only in a channel the bot is a
    # member of (`member`): the app never reads a conversation it was not invited to.
    def self.thread_history(channel:, thread_ts:, member: false, limit: 200, pages: 20)
      messages = []
      cursor = nil
      token = bot_token
      pages.times do
        body = { channel: channel, ts: thread_ts, limit: limit, cursor: cursor }
        data = call_as(token, "conversations.replies", body)
        if member && token != user_token && user_token.present? && data.is_a?(Hash) && data["error"] == "not_allowed_token_type"
          token = user_token
          data = call_as(token, "conversations.replies", body)
        end
        unless data.is_a?(Hash) && data["ok"] && data["messages"].is_a?(Array)
          error = messages.empty? ? data&.dig("error") || "unreachable" : nil
          return { "messages" => messages, "complete" => false, "error" => error }
        end

        messages.concat(data["messages"])
        cursor = data["has_more"] && data.dig("response_metadata", "next_cursor").presence
        return { "messages" => messages, "complete" => true, "error" => nil } if cursor.blank?
      end
      { "messages" => messages, "complete" => false, "error" => nil }
    end

    # Only the person who acted sees it. The address comes from the signed payload, and only Slack's own host is called.
    def self.respond(response_url:, text:, blocks: nil, replace: false)
      uri = URI.parse(response_url.to_s)
      return false unless uri.is_a?(URI::HTTPS) && uri.host == "hooks.slack.com"

      body = { response_type: "ephemeral", replace_original: replace, text: text.to_s.first(3900), blocks: blocks }
      deliver(uri, body).is_a?(Net::HTTPSuccess)
    rescue StandardError => e
      Rails.logger.warn("[coworkers.slack] respond failed: #{e.class}")
      false
    end

    # The value of a project button: signed, so a click cannot pick a project for another person (CYRA-1157).
    # It points at the conversation and never carries its text: the click reads the conversation again.
    def self.ticket_choice(choice)
      Rails.application.message_verifier(TICKET_PURPOSE).generate(choice, expires_in: 15.minutes)
    end

    def self.read_ticket_choice(value)
      Rails.application.message_verifier(TICKET_PURPOSE).verified(value.to_s)
    end

    def self.call(method, body) = call_as(bot_token, method, body)

    def self.call_as(token, method, body)
      return nil unless configured?

      JSON.parse(deliver(URI.join(API, method), body, "Authorization" => "Bearer #{token}").body)
    rescue StandardError => e
      Rails.logger.warn("[coworkers.slack] #{method} failed: #{e.class}")
      nil
    end

    def self.deliver(uri, body, headers = {})
      request = Net::HTTP::Post.new(uri, { "Content-Type" => "application/json; charset=utf-8" }.merge(headers))
      request.body = body.compact.to_json
      Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 3, read_timeout: 5) { |http| http.request(request) }
    end
  end
end
