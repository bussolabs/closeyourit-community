# frozen_string_literal: true

module PushNotifications
  # What a phone receives (CYRA-1137): the ticket code and a generic sentence, never the text of the
  # question or the ticket. The payload crosses Apple's and Google's servers and shows on a locked
  # screen; the rest is downloaded by the app after sign-in. Over MAX_BYTES it is not sent at all.
  class Message
    MAX_BYTES = 3000

    attr_reader :kind, :title, :body, :data, :collapse_id, :organization_id

    # A visible notification about a ticket: the code as title, a fixed sentence as body.
    def self.ticket(kind:, ticket:, question: nil)
      new(kind: kind, organization_id: ticket.project.organization_id,
          title: ticket.code, body: I18n.t("push_notifications.messages.#{kind}"),
          data: ticket_data(ticket, question), collapse_id: collapse_id_for(ticket, question, kind))
    end

    # The invisible message that makes the app withdraw the notification of a settled question.
    def self.withdraw_question(question:)
      new(kind: "question_settled", organization_id: question.ticket.project.organization_id,
          data: ticket_data(question.ticket, question),
          collapse_id: collapse_id_for(question.ticket, question, "question_asked"), silent: true)
    end

    def self.ticket_data(ticket, question)
      { "ticket_id" => ticket.id, "ticket_code" => ticket.code,
        "question_id" => question&.id, "round_id" => question&.round_id }.compact
    end

    def self.collapse_id_for(ticket, question, kind) = question ? "question-#{question.id}" : "ticket-#{ticket.id}-#{kind}"
    private_class_method :ticket_data, :collapse_id_for

    def initialize(kind:, data:, title: nil, body: nil, collapse_id: nil, silent: false, organization_id: nil)
      @organization_id = organization_id
      @kind = kind.to_s
      @title = title
      @body = body
      @collapse_id = collapse_id
      @silent = silent
      # Google wants string values; Apple reads the same keys next to "aps".
      @data = data.to_h { |key, value| [ key.to_s, value.to_s ] }.merge("kind" => @kind)
    end

    def silent? = @silent

    def apns_payload
      aps = silent? ? { "content-available" => 1 } : { "alert" => { "title" => title, "body" => body }, "sound" => "default" }
      { "aps" => aps }.merge(data)
    end

    def fcm_message(token)
      android = { "priority" => silent? ? "normal" : "high" }
      android["collapse_key"] = collapse_id if collapse_id
      message = { "token" => token.to_s, "data" => data, "android" => android }
      message["notification"] = { "title" => title, "body" => body } unless silent?
      { "message" => message }
    end

    def within_limit? = [ apns_payload.to_json.bytesize, fcm_message("").to_json.bytesize ].max <= MAX_BYTES
  end
end
