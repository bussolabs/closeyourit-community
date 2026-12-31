# frozen_string_literal: true

module Coworkers
  module Rooms
    class TicketAccess
      def initialize(account:, organization:, entry:, audience:)
        @account = account
        @organization = organization
        @entry = entry
        @audience = audience
      end

      # A missing ticket, project or team link never broadens the message audience.
      def readable(messages)
        tickets = visible.tickets.where("ticketing_tickets.id = chat_messages.coworker_ticket_id")
                         .where("ticketing_tickets.project_id = chat_messages.coworker_project_id")
        links = Connections::CoworkerProject.where("connections_coworker_projects.id = chat_messages.coworker_link_id")
                           .where("connections_coworker_projects.project_id = chat_messages.coworker_project_id")
        ordinary = messages.where(coworker_ticket_id: nil)
        restricted = messages.where(tickets.arel.exists)
        ordinary.or(restricted.where(coworker_link_id: nil)).or(restricted.where(links.arel.exists))
      end

      def choices(query, routing)
        pattern = "%#{Ticketing::Ticket.sanitize_sql_like(query)}%"
        candidates.joins(:project).where("ticketing_tickets.title ILIKE ? OR concat(projects.key, '-', ticketing_tickets.number) ILIKE ?",
                                        pattern, pattern).order(updated_at: :desc, id: :asc).limit(20).preload(:project).map do |ticket|
          attrs = attributes(ticket)
          { code: ticket.code, title: ticket.title, routing: routing.allowed(ticket.project_id),
            token: verifier.generate(attrs.values, purpose: @audience.revision, expires_in: 8.hours) }
        end
      end

      def selection(token)
        return {} if token.nil? || token == ""

        values = verifier.verified(token, purpose: @audience.revision) if token.is_a?(String)
        raise ActiveRecord::RecordNotFound unless values.is_a?(Array)

        ticket = candidates.lock("FOR SHARE").find(values.first)
        selected = attributes(ticket)
        raise ActiveRecord::RecordNotFound unless values == selected.values

        selected
      end

      private

      def verifier = Rails.application.message_verifier(:coworker_ticket_selection)
      def visible = @visible ||= Authorization::VisibleScope.new(account: @account, organization: @organization)

      def candidates
        tickets = visible.tickets
        if @entry.team?
          common = Chat::CommonScope.new(accounts: @audience.people, organization: @organization)
          tickets = tickets.where(project_id: common.project_ids)
        end
        tickets = tickets.where(project_id: links.keys) if @entry.team_id
        tickets = tickets.where(project_id: @entry.project_ids) if @entry.project_ids
        tickets
      end

      def links
        @links ||= Connections::CoworkerProject.where(team_id: @entry.team_id).pluck(:project_id, :id).to_h
      end

      def attributes(ticket)
        { coworker_ticket_id: ticket.id, coworker_project_id: ticket.project_id, coworker_link_id: (@entry.team_id && links.fetch(ticket.project_id)) }
      end
    end
  end
end
