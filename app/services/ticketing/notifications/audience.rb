# frozen_string_literal: true

module Ticketing
  module Notifications
    # Chi, tra gli account dati, può ricevere gli avvisi di un ticket: solo chi vede il suo progetto
    # ADESSO (CYRA-1205). Il controllo sta al momento dell'invio, non sulle iscrizioni: chi perde
    # l'accesso (link tolto, team, gruppo, ruolo) smette di ricevere, chi lo riottiene torna a ricevere
    # senza reiscriversi. Una sola valutazione per invio con VisibleScope.project_ids_by_account:
    # query fisse, indipendenti dal numero di destinatari (prosopite).
    class Audience
      def self.call(...) = new(...).call

      def initialize(ticket:, accounts:)
        @ticket = ticket
        @accounts = Array(accounts).compact.uniq(&:id)
      end

      # Gli account che vedono il progetto del ticket, nell'ordine ricevuto.
      def call
        return [] if @accounts.empty?

        project = @ticket.project
        visible = Authorization::VisibleScope.project_ids_by_account(accounts: @accounts, organization: project.organization)
        @accounts.select { |account| visible.fetch(account.id, Set.new).include?(project.id) }
      end
    end
  end
end
