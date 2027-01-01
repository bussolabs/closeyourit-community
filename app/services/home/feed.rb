# frozen_string_literal: true

module Home
  # Tipi condivisi da chi COMPONE il feed della home e da chi compone la pila delle approvazioni
  # (CYRA-262). Stanno qui, e non dentro Home::ActionInbox, perché due lettori della stessa forma
  # sono l'inizio di due forme diverse: la pagina Approvazioni rende gli stessi Item della home,
  # con gli stessi Action già gated.
  module Feed
    # Azione veloce di una riga. `params` = campi nascosti che identificano il record al controller
    # (es. { ticket_id: … }). `needs_reason` → il pulsante chiede un motivo obbligatorio invece di
    # essere un submit secco.
    Action = Data.define(:key, :path, :method, :variant, :needs_reason, :params)

    # The status of the ticket behind a row: label and color, ready for Ui::BadgeComponent. Nil on a secret
    # change, which has no ticket. CYRA-316
    Badge = Data.define(:label, :color)

    # The project of a row, key and full name: the key alone says nothing to who did not create it. CYRA-319
    ProjectRef = Data.define(:key, :name)

    # One row of the queue. `key` = "kind:uuid", the name of the card in every address. `sort_at` = since when it
    # waits. `waiting_since` = I asked for details and nobody answered yet. `state` = what the page filters and
    # counts on (Home::Approvals::Queue::STATES). CYRA-290
    #
    # `bulk_approvable` only decides whether the checkbox shows: the gate is Detail::Card#bulk_approvable?.
    # `code` is the ticket's, nil where there is no ticket. `no_report` = nothing delivered to read.
    # CYRA-284, CYRA-303, CYRA-863
    Item = Data.define(:kind, :icon, :tone, :title, :subtitle, :meta, :url, :sort_at, :dom_id, :key,
                       :waiting_since, :actions, :bulk_approvable, :state, :ticket_status,
                       :code, :project, :no_report)

    # Sezione (famiglia): `items` già tagliati al limite, `total` = conteggio pieno.
    Section = Data.define(:key, :items, :total, :more_url) do
      def any? = total.positive?
      def more_count = [ total - items.size, 0 ].max
    end

    # The defaults: who builds an Item passes only what it has.
    def self.item(actions: [], key: nil, waiting_since: nil,
                  bulk_approvable: false, state: nil, ticket_status: nil, code: nil,
                  project: nil, no_report: false, **attributes)
      Item.new(actions: actions, key: key, waiting_since: waiting_since,
               bulk_approvable: bulk_approvable, state: state, ticket_status: ticket_status,
               code: code, project: project, no_report: no_report, **attributes)
    end
  end
end
