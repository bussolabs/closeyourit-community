module Slack
  # Ticket shortcuts and alert buttons share the events gate (CYRA-1157, CYRA-1156): Slack's
  # signature over the raw body; the work runs in a job because Slack wants an answer within three seconds.
  class InteractionsController < ActionController::API
    def create
      body = request.raw_post
      verified = Coworkers::Slack.verified?(timestamp: request.headers["X-Slack-Request-Timestamp"],
                                            signature: request.headers["X-Slack-Signature"], body: body)
      return head :not_found unless verified

      payload = JSON.parse(Rack::Utils.parse_query(body)["payload"].to_s)
      return head :ok unless payload.is_a?(Hash)

      if (click = click_from(payload))
        Alerting::SlackActionJob.perform_later(click)
      elsif ticket_action?(payload)
        Coworkers::SlackInteractionJob.perform_later(payload.slice(*Coworkers::SlackInteractionJob::KEYS))
      end
      head :ok
    rescue JSON::ParserError
      head :ok
    end

    private

    def ticket_action?(payload)
      return payload["callback_id"] == Coworkers::SlackInteractionJob::CALLBACK if payload["type"] == "message_action"
      return false unless payload["type"] == "block_actions"

      Array(payload["actions"]).any? { |action| action["action_id"].to_s.start_with?("#{Coworkers::SlackInteractionJob::PICK}:") }
    end

    # Only our three buttons: the link buttons open a page in the browser and need nothing from us.
    def click_from(payload)
      action = Array(payload["actions"]).first || {}
      return nil unless payload["type"] == "block_actions" && Alerting::SlackAction::ACTIONS.include?(action["action_id"])

      { "team_id" => payload.dig("team", "id") || payload.dig("user", "team_id"), "user_id" => payload.dig("user", "id"),
        "channel" => payload.dig("container", "channel_id") || payload.dig("channel", "id"),
        "ts" => payload.dig("container", "message_ts") || payload.dig("message", "ts"),
        "action" => action["action_id"], "action_ts" => action["action_ts"] }
    end
  end
end
