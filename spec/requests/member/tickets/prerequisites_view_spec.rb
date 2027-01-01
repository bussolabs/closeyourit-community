# frozen_string_literal: true

require "rails_helper"

# CYRA-623 — the lists carry the same «blocked» mark the board shows, on a ticket held by an open
# prerequisite.
RSpec.describe "Member::Tickets — prerequisiti in vista", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let(:project) { create(:project, organization: org) }
  let(:aperto) { create(:ticket_status, organization: org, code: "open", label: "Open") }
  let(:ticket) { create(:ticket, organization: org, project:, status: aperto) }
  let(:blocker) { create(:ticket, organization: org, project:, status: aperto) }

  before do
    create(:membership, account: owner, organization: org, role: :owner)
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  describe "il segno «bloccato» nelle liste" do
    it "compare sulla riga del ticket trattenuto, e non su quella libera" do
      create(:ticket_dependency, ticket:, blocker:)
      libero = create(:ticket, organization: org, project:, status: aperto)
      sign_in(owner)

      get list_member_tickets_path

      expect(response.body).to include("ticket-list-blocked-#{ticket.id}")
      expect(response.body).not_to include("ticket-list-blocked-#{libero.id}")
    end

    # Con OGNI riga bloccata il conto non deve crescere: il segno esce da un'unica interrogazione
    # aggregata, mai da un controllo per riga. Il confronto è a PARITÀ DI RIGHE — dieci righe pulite
    # contro dieci righe tutte bloccate — perché altrimenti si misurerebbe il costo di avere più
    # ticket, che non è quello che questo lavoro tocca.
    it "con ogni riga bloccata il costo è lo stesso di righe tutte pulite" do
      pulite = allow_n_plus_one do
        10.times.map { create(:ticket, organization: org, project:, status: aperto) }
      end
      sign_in(owner)
      get list_member_tickets_path
      tutte_pulite = captured_sql { get list_member_tickets_path }.size

      allow_n_plus_one do
        pulite.each do |riga|
          create(:ticket_dependency, ticket: riga,
                                     blocker: create(:ticket, organization: org, project:, status: aperto))
        end
      end
      tutte_bloccate = captured_sql { get list_member_tickets_path }.size

      expect(response).to have_http_status(:ok)
      expect(tutte_bloccate).to eq(tutte_pulite)
    end
  end
end
