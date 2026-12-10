module Coworkers
  # A ticket from a Slack conversation (CYRA-1157), through the same creation as Telegram: kind bug, default
  # status and priority. Title from the first copied message, the excerpt as description, then what is missing
  # and where the conversation is. Its origin is Slack: text from other people, so it always waits for a person.
  class SlackTicket < ApplicationService
    TITLE_MAX = 120

    def initialize(account:, organization:, project:, excerpt:, source:)
      @account = account
      @organization = organization
      @project = project
      @excerpt = excerpt
      @source = source
    end

    def call
      Ticketing::CreateTicket.call(
        organization: @organization, reporter: @account, true_actor: @account, use_project_owner: true,
        origin: :slack,
        params: {
          project_id: @project.id, kind: :bug, title: title, description: description,
          status_id: default_status&.id, priority_id: default_priority&.id
        }
      )
    end

    private

    def title
      first = @excerpt.texts.first.to_s.split("\n", 2).first.to_s.strip
      (first.presence || t("untitled")).truncate(TITLE_MAX)
    end

    # The conversation is cut, never the lines saying what is missing and where it came from.
    def description
      footer = [ @excerpt.note(@account.effective_locale), t("source", url: @source) ].compact.join("\n\n")
      thread = @excerpt.texts.join("\n\n").truncate(Ticketing::Constants::DESCRIPTION_MAX_CHARS - footer.length - 2)
      [ thread, footer ].compact_blank.join("\n\n")
    end

    def default_status
      @organization.ticket_statuses.find_by(code: "open") || @organization.ticket_statuses.active.ordered.first
    end

    def default_priority
      @organization.ticket_priorities.find_by(code: "medium") || @organization.ticket_priorities.active.ordered.first
    end

    def t(key, **args) = I18n.t("member.coworkers.slack.ticket.#{key}", locale: @account.effective_locale, **args)
  end
end
