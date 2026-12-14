# frozen_string_literal: true

require "rails_helper"

# CYRA-1277 — il ticket dal solo UUID, come arriva dal link della scheda web (che non porta il
# progetto). Gli stessi permessi della scheda del sito: fuori dai progetti visibili il ticket non
# esiste, e la risposta deve essere identica a quella di un UUID che non c'è (anti-enumerazione).
RSpec.describe "Cli::V1::Tickets lookup", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, project:, organization:, title: "Titolo riservato", description: "Descrizione riservata") }

  # Membro con visibilità ristretta: vede solo i progetti a cui è assegnato.
  let(:member) { create(:account).tap { |account| create(:membership, account:, organization:, role: :member) } }

  def headers_for(account, org = organization)
    secret = Accounts::ApiTokens::Issue.call(account:, organization: org, name: "CLI").value[:secret]
    { "Authorization" => "Bearer #{secret}" }
  end

  def lookup(id, headers)
    get "/cli/v1/tickets/#{id}", headers: headers
    response
  end

  # Tutto ciò che un client può leggere della risposta, così il confronto non lascia fuori niente.
  def fingerprint(response)
    { status: response.status, media_type: response.media_type, body: response.body }
  end

  def expect_no_ticket_data(response)
    expect(response.body).not_to include(ticket.id, ticket.code, "Titolo riservato", "Descrizione riservata")
  end

  context "con un ticket visibile" do
    before { create(:project_membership, account: member, project:) }

    it "restituisce codice, titolo, stato e descrizione senza conoscere il progetto" do
      lookup(ticket.id, headers_for(member))

      expect(response).to have_http_status(:ok)
      data = response.parsed_body["data"]
      expect(data).to include("id" => ticket.id, "code" => ticket.code, "title" => "Titolo riservato",
                              "status" => ticket.status.label, "description" => "Descrizione riservata")
    end

    it "restituisce gli stessi dati del dettaglio dentro il progetto" do
      headers = headers_for(member)
      get "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers
      dal_progetto = response.parsed_body

      expect(lookup(ticket.id, headers).parsed_body).to eq(dal_progetto)
    end

    # CYRA-1420 — the lookup reuses the detail, so it carries the queue hold reason too (null here: not allowed).
    it "carries the queue hold reason key like the detail" do
      lookup(ticket.id, headers_for(member))

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]).to have_key("agent_hold_reason")
      expect(response.parsed_body.dig("data", "agent_hold_reason")).to be_nil
    end

    it "smette di restituirlo appena la persona perde il progetto" do
      headers = headers_for(member)
      expect(lookup(ticket.id, headers)).to have_http_status(:ok)

      Connections::ProjectMembership.where(account: member, project:).destroy_all
      negato = fingerprint(lookup(ticket.id, headers))

      expect(negato).to eq(fingerprint(lookup(SecureRandom.uuid, headers)))
      expect(negato[:status]).to eq(404)
      expect_no_ticket_data(response)
    end
  end

  context "con un ticket di un progetto non visibile" do
    it "risponde parola per parola come per un ticket inesistente" do
      headers = headers_for(member)
      negato = fingerprint(lookup(ticket.id, headers))
      expect_no_ticket_data(response)
      inesistente = fingerprint(lookup(SecureRandom.uuid, headers))

      expect(negato).to eq(inesistente)
      expect(negato[:status]).to eq(404)
      expect(response.parsed_body.dig("error", "code")).to eq("R404-SYSTEM-001")
    end
  end

  context "con un ticket di un'altra organizzazione" do
    let(:other_organization) { create(:organization) }
    let(:other_project) { create(:project, organization: other_organization) }
    let(:foreign) { create(:ticket, project: other_project, organization: other_organization) }

    # Owner di entrambe: il token è legato alla PRIMA org, e la ricerca resta lì anche se la persona
    # vedrebbe il ticket entrando nell'altra.
    let(:owner) do
      create(:account).tap do |account|
        create(:membership, account:, organization:, role: :owner)
        create(:membership, account:, organization: other_organization, role: :owner)
      end
    end

    it "cerca solo nell'organizzazione del token e risponde come per un ticket inesistente" do
      headers = headers_for(owner)
      negato = fingerprint(lookup(foreign.id, headers))

      expect(negato).to eq(fingerprint(lookup(SecureRandom.uuid, headers)))
      expect(negato[:status]).to eq(404)
      expect(response.body).not_to include(foreign.id, foreign.code, foreign.title)
    end

    it "lo restituisce col token dell'altra organizzazione" do
      expect(lookup(foreign.id, headers_for(owner, other_organization))).to have_http_status(:ok)
    end
  end

  it "risponde come per un ticket inesistente anche a un identificativo malformato" do
    headers = headers_for(member)

    expect(fingerprint(lookup("non-un-uuid", headers))).to eq(fingerprint(lookup(SecureRandom.uuid, headers)))
  end

  context "senza un accesso valido" do
    it "senza token risponde 401 e nessun dato del ticket" do
      lookup(ticket.id, {})

      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body.dig("error", "code")).to eq("R401-CLIAUTH-001")
      expect_no_ticket_data(response)
    end

    it "con un token non valido risponde 401 e nessun dato del ticket" do
      lookup(ticket.id, { "Authorization" => "Bearer non-valido" })

      expect(response).to have_http_status(:unauthorized)
      expect(response.parsed_body.dig("error", "code")).to eq("R401-CLIAUTH-001")
      expect_no_ticket_data(response)
    end
  end
end
