module Coworkers
  # "Create CloseYourIt ticket" from a Slack message menu, and the project buttons it may offer (CYRA-1157).
  # The project comes from the conversation when exactly one visible project matches; otherwise the person picks it.
  # What of the conversation is copied is decided by Coworkers::SlackConversation with the project the ticket goes to,
  # on the shortcut and again on the click.
  class SlackInteractionJob < ApplicationJob
    queue_as :default
    KEYS = %w[type callback_id trigger_id team user channel message actions response_url].freeze
    CALLBACK = "create_ticket".freeze
    PICK = "ticket_project".freeze
    MAX_BUTTONS = 100
    # The fields of the chosen message kept for a click, when the app cannot read the thread.
    MESSAGE = %w[ts user text bot_id subtype].freeze

    def perform(payload)
      case payload["type"]
      when "message_action" then shortcut(payload) if payload["callback_id"] == CALLBACK
      when "block_actions" then pick(payload)
      end
    end

    private

    def shortcut(payload)
      link = member_link(payload)
      return if link.nil?

      message = payload["message"].is_a?(Hash) ? payload["message"] : {}
      conversation = { "team" => payload.dig("team", "id"), "user" => payload.dig("user", "id"), "domain" => payload.dig("team", "domain"),
                       "channel" => payload.dig("channel", "id"), "ts" => message["thread_ts"] || message["ts"], "message" => message["ts"],
                       "request" => payload["trigger_id"].to_s }
      chosen = message.slice(*MESSAGE)
      Rails.cache.write(message_key(conversation), chosen, expires_in: 15.minutes)
      thread = read(conversation, chosen)
      widest = thread.excerpt(solo: thread.private?)
      return respond(payload, nothing(link, widest)) if widest.empty?

      # The project is matched on what any project could receive: the creator's own messages in a private channel.
      # Every such message counts, also those the excerpt leaves out for its length.
      excerpt = thread.excerpt
      projects = visible_projects(link).to_a
      matches = SlackProjectMatch.call(projects: projects, text: thread.clues.join("\n"))
      return once(conversation) { create(payload, link, conversation, thread, matches.first) } if matches.one?

      offer(payload, link, conversation, excerpt, matches.presence || projects)
    end

    # The click is trusted only if Slack signed it, the value is ours, and it comes from the person it was shown to.
    # Access is checked and the conversation read again: what changed since the shortcut counts.
    def pick(payload)
      action = Array(payload["actions"]).find { |candidate| candidate["action_id"].to_s.start_with?("#{PICK}:") }
      choice = action && Slack.read_ticket_choice(action["value"])
      return unless choice.is_a?(Hash) && choice["team"] == payload.dig("team", "id") && choice["user"] == payload.dig("user", "id")

      link = member_link(payload)
      return if link.nil?

      project = visible_projects(link).find_by(id: choice["project"])
      return respond(payload, t(link, "project_gone"), replace: true) if project.nil?

      thread = read(choice, Rails.cache.read(message_key(choice)))
      once(choice) { create(payload, link, choice, thread, project) }
    end

    # Read once per action; what of it is copied is decided with the project (SlackConversation::Thread#excerpt).
    def read(conversation, fallback)
      SlackConversation.read(channel: conversation["channel"], thread_ts: conversation["ts"], message_ts: conversation["message"],
                             user: conversation["user"], fallback: fallback)
    end

    # One ticket per shortcut: the shortcut and every button it offered share its request, so a redelivery
    # or two quick clicks on different projects open a single ticket. The request is spent only once the
    # ticket exists: after a failed creation, or on a retry, it works again. Buttons expire before the key.
    # Without Slack's trigger id the thread stands in for the request. The cache (Solid Cache) is shared by every worker.
    def once(conversation)
      key = "coworkers:slack-ticket:#{request_digest(conversation)}"
      return false unless Rails.cache.write(key, true, unless_exist: true, expires_in: 1.hour)

      created = false
      begin
        created = yield
      ensure
        Rails.cache.delete(key) unless created
      end
    end

    # The chosen message stays on the server for the click, never inside the button.
    def message_key(conversation) = "coworkers:slack-ticket-message:#{request_digest(conversation)}"

    def request_digest(conversation)
      request = conversation["request"].presence || [ conversation["channel"], conversation["ts"] ].join(":")
      Digest::SHA256.hexdigest([ conversation["team"], request ].join(":"))
    end

    # The link outlives the membership and the organization may be suspended: both are checked on every action.
    def member_link(payload)
      link = SlackLink.find_by(slack_team_id: payload.dig("team", "id"), slack_user_id: payload.dig("user", "id"))
      if link.nil?
        respond(payload, I18n.t("member.coworkers.slack.ticket.link_first"))
        return
      end

      member = Connections::Membership.exists?(account_id: link.account_id, organization_id: link.organization_id)
      return link if member && !link.organization.suspended?

      respond(payload, t(link, "not_member"))
      nil
    end

    def visible_projects(link)
      scope = Authorization::VisibleScope.new(account: link.account, organization: link.organization)
      scope.projects.includes(:github_repository).order(:key)
    end

    # Nobody but the creator reads the project now: the organization's members and the platform's gods, who
    # see every project, are all counted. Asked only for a private channel, on the click as on the shortcut.
    def only_reader?(link, project)
      members = Connections::Membership.where(organization_id: link.organization_id).select(:account_id)
      others = Accounts::Account.where(id: members).or(Accounts::Account.where(god: true)).where.not(id: link.account_id)
      visible = Authorization::VisibleScope.project_ids_by_account(accounts: others.to_a, organization: link.organization)
      visible.values.none? { |ids| ids.include?(project.id) }
    end

    # Buttons carry a signed pointer to the conversation and the project, never the conversation's text.
    # Up to MAX_BUTTONS of the projects the person sees, in rows of 25 as Slack allows: never a project beyond them.
    def offer(payload, link, conversation, excerpt, projects)
      return respond(payload, t(link, "no_projects")) if projects.empty?

      buttons = projects.first(MAX_BUTTONS).map do |project|
        { type: "button", action_id: "#{PICK}:#{project.id}", text: { type: "plain_text", text: "#{project.key} · #{project.name}".first(75) },
          value: Slack.ticket_choice(conversation.merge("project" => project.id)) }
      end
      text = [ t(link, "pick"), notice(link, excerpt) ].compact.join("\n")
      blocks = [ { type: "section", text: { type: "plain_text", text: text } } ] +
               buttons.each_slice(25).map { |slice| { type: "actions", elements: slice } }
      respond(payload, text, blocks: blocks)
    end

    # True once the ticket exists, even when its link could not be posted in the thread: an error after the
    # creation must not free the request, or the job's retry would open the same ticket again.
    def create(payload, link, conversation, thread, project)
      excerpt = thread.excerpt(solo: thread.private? && only_reader?(link, project))
      if excerpt.empty?
        respond(payload, nothing(link, excerpt), replace: payload["type"] == "block_actions")
        return false
      end

      result = SlackTicket.call(account: link.account, organization: link.organization, project: project,
                                excerpt: excerpt, source: source(conversation))
      unless result.ok?
        respond(payload, t(link, "failed", error: result.error.message))
        return false
      end

      announce(payload, link, conversation, excerpt, result.value)
      true
    end

    # The link goes in the thread; the person also gets it privately, with what was left out of the ticket.
    def announce(payload, link, conversation, excerpt, ticket)
      text = created_text(link, ticket)
      posted = Slack.post(channel: conversation["channel"], thread_ts: conversation["ts"], text: text)
      summary = [ text, excerpt.note(link.account.effective_locale), notice(link, excerpt) ]
      summary << t(link, "not_in_thread") unless posted&.dig("ok")
      respond(payload, summary.compact.join("\n"), replace: payload["type"] == "block_actions")
    rescue StandardError => e
      Rails.logger.warn("[coworkers.slack] ticket #{ticket.code} created, link not delivered: #{e.class}")
    end

    def nothing(link, excerpt) = [ t(link, "nothing"), notice(link, excerpt) ].compact.join("\n")

    # What the app is missing, when Slack refused to show the thread or to say which conversation it is.
    def notice(link, excerpt)
      return t(link, "unreadable", error: excerpt.error) if excerpt.error

      t(link, "unverified", error: excerpt.unverified) if excerpt.unverified
    end

    def created_text(link, ticket)
      title = ticket.title.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
      t(link, "created", code: ticket.code, title: title, url: "#{App::Host.base_url}/member/tickets/#{ticket.id}")
    end

    # Where the ticket came from: the chosen message's address on Slack when the workspace is known.
    def source(conversation)
      domain = conversation["domain"].to_s
      return "Slack #{conversation['channel']}" unless domain.match?(/\A[a-z0-9-]+\z/)

      ts = (conversation["message"] || conversation["ts"]).to_s.delete(".")
      thread = "?thread_ts=#{conversation['ts']}" if conversation["message"].present? && conversation["message"] != conversation["ts"]
      "https://#{domain}.slack.com/archives/#{conversation['channel']}/p#{ts}#{thread}"
    end

    def respond(payload, text, blocks: nil, replace: false)
      Slack.respond(response_url: payload["response_url"], text: text, blocks: blocks, replace: replace)
    end

    def t(link, key, **args) = I18n.t("member.coworkers.slack.ticket.#{key}", locale: link.account.effective_locale, **args)
  end
end
