# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Cli::V1::Tickets", type: :request do
  let(:account) { create(:account) }
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }

  before { create(:membership, account:, organization:, role: :owner) }

  let(:secret) { Accounts::ApiTokens::Issue.call(account:, organization:, name: "CLI").value[:secret] }
  let(:headers) { { "Authorization" => "Bearer #{secret}" } }

  # Membro che VEDE il progetto (project_membership) ma senza permessi di gestione ticket → testa il 403.
  def member_headers
    member = create(:account)
    create(:membership, account: member, organization:, role: :member)
    create(:project_membership, account: member, project:)
    member_secret = Accounts::ApiTokens::Issue.call(account: member, organization:, name: "CLI").value[:secret]
    { "Authorization" => "Bearer #{member_secret}" }
  end

  it "index → 200 con i ticket del progetto e meta" do
    ticket = create(:ticket, project:, organization:)
    get "/cli/v1/projects/#{project.id}/tickets", headers: headers

    expect(response).to have_http_status(:ok)
    ids = response.parsed_body["data"].map { |t| t["id"] }
    expect(ids).to include(ticket.id)
    expect(response.parsed_body["meta"]).to include("total")
  end

  # CYRA-1417 — when the ticket's history last moved, read once for the whole page.
  describe "GET index last_activity_at" do
    def listed
      get "/cli/v1/projects/#{project.id}/tickets", headers: headers
      response.parsed_body["data"].index_by { |t| t["id"] }
    end

    def event_queries
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("ticketing_events") }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { listed }
      queries
    end

    it "is null for a ticket without events" do
      ticket = create(:ticket, project:, organization:)
      Ticketing::Event.where(ticket:).delete_all

      row = listed[ticket.id]

      expect(row).to have_key("last_activity_at")
      expect(row["last_activity_at"]).to be_nil
    end

    it "is the latest event's date for a ticket with many events" do
      ticket = create(:ticket, project:, organization:)
      create(:ticket_event, ticket:, created_at: 3.days.ago)
      latest = create(:ticket_event, ticket:, created_at: 1.hour.ago)
      create(:ticket_event, ticket:, created_at: 2.days.ago)

      expect(Time.zone.parse(listed[ticket.id]["last_activity_at"])).to be_within(1.second).of(latest.created_at)
    end

    it "gives each ticket of the same page its own latest date, never the page's" do
      older = create(:ticket, project:, organization:)
      create(:ticket_event, ticket: older, created_at: 4.days.ago)
      older_latest = create(:ticket_event, ticket: older, created_at: 3.days.ago)
      newer = create(:ticket, project:, organization:)
      create(:ticket_event, ticket: newer, created_at: 2.days.ago)
      newer_latest = create(:ticket_event, ticket: newer, created_at: 10.minutes.ago)

      rows = listed

      expect(Time.zone.parse(rows[older.id]["last_activity_at"])).to be_within(1.second).of(older_latest.created_at)
      expect(Time.zone.parse(rows[newer.id]["last_activity_at"])).to be_within(1.second).of(newer_latest.created_at)
    end

    it "shows a newer event even when the ticket itself did not change" do
      ticket = create(:ticket, project:, organization:)
      ticket.update_columns(updated_at: 5.days.ago)
      event = create(:ticket_event, ticket:, created_at: 1.minute.ago)

      row = listed[ticket.id]

      expect(Time.zone.parse(row["last_activity_at"])).to be_within(1.second).of(event.created_at)
      expect(Time.zone.parse(row["updated_at"])).to be < 4.days.ago
    end

    it "ignores events of a ticket in another project" do
      ticket = create(:ticket, project:, organization:)
      create(:ticket_event, ticket:, created_at: 2.days.ago)
      other = create(:ticket, project: create(:project, organization:), organization:)
      create(:ticket_event, ticket: other, created_at: 1.minute.ago)

      rows = listed

      expect(Time.zone.parse(rows[ticket.id]["last_activity_at"])).to be < 1.day.ago
      expect(rows).not_to have_key(other.id)
    end

    it "reads the events once per page, however many tickets it holds" do
      # Fixture bulk and the first of two requests repeat per record/per request by design: not a
      # production N+1. The page with many rows stays under Prosopite's scan.
      one_row = allow_n_plus_one do
        create(:ticket_event, ticket: create(:ticket, project:, organization:))
        rows = event_queries
        3.times { create(:ticket_event, ticket: create(:ticket, project:, organization:)) }
        rows
      end
      many_rows = event_queries

      expect(one_row.size).to eq(1)
      expect(many_rows.size).to eq(one_row.size)
    end

    it "is left out of the single ticket's detail" do
      ticket = create(:ticket, project:, organization:)
      create(:ticket_event, ticket:)

      get "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers

      expect(response.parsed_body["data"]).not_to have_key("last_activity_at")
    end
  end

  describe "GET index filters for the caller's own work" do
    let(:done_status) { create(:ticket_status, organization:, category: :done) }

    def listed_ids(params)
      get "/cli/v1/projects/#{project.id}/tickets", params:, headers: headers
      response.parsed_body["data"].map { |t| t["id"] }
    end

    it "assignee=me keeps only the tickets assigned to the token's account" do
      mine = create(:ticket, project:, organization:, assignee: account)
      unassigned = create(:ticket, project:, organization:)

      ids = listed_ids(assignee: "me")

      expect(ids).to include(mine.id)
      expect(ids).not_to include(unassigned.id)
    end

    it "open=true leaves out the tickets whose status is done" do
      open_ticket = create(:ticket, project:, organization:)
      closed = create(:ticket, project:, organization:, status: done_status)

      ids = listed_ids(open: "true")

      expect(ids).to include(open_ticket.id)
      expect(ids).not_to include(closed.id)
    end

    it "rejects an assignee other than me instead of listing everything" do
      get "/cli/v1/projects/#{project.id}/tickets", params: { assignee: "someone" }, headers: headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "code")).to eq("R422-TICKET-015")
    end
  end

  it "show → 200 con code e title" do
    ticket = create(:ticket, project:, organization:)
    get "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers
    data = response.parsed_body["data"]
    expect(data["id"]).to eq(ticket.id)
    expect(data["code"]).to eq(ticket.code)
  end

  describe "GET show — corpo completo (canale d'analisi: la CLI vede tutto ciò che vede la show web)" do
    it "bug: espone description, scenari BDD, DoD, analisi tecnica, weight, persone, milestone e platforms" do
      platform = create(:platform, organization:)
      project.platforms << platform
      milestone = create(:milestone, project:)
      assignee = create(:account).tap { |a| create(:membership, account: a, organization:, role: :member) }
      ticket = create(:ticket, project:, organization:, with_default_body: false,
                      description: "Contesto generale del bug",
                      technical_analysis: "stack trace + N+1 su Dashboard#show",
                      scenarios_attributes: [ { title: "Login", step_given: "utente loggato", step_when: "apre la dashboard",
                                                step_then: "errore 500", step_expected: "dashboard caricata" } ],
                      conditions_attributes: [ { text: "la dashboard carica senza errori" } ],
                      weight: 3, assignee:, milestone:, platforms: [ platform ])

      get "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers

      data = response.parsed_body["data"]
      expect(data["description"]).to eq("Contesto generale del bug")
      expect(data["technical_analysis"]).to eq("stack trace + N+1 su Dashboard#show")
      expect(data["scenarios"].first).to include("step_given" => "utente loggato", "step_expected" => "dashboard caricata")
      expect(data["conditions"]).to eq([ { "text" => "la dashboard carica senza errori" } ])
      expect(data["weight"]).to eq(3)
      expect(data["votes_count"]).to eq(0)
      expect(data["assignee"]).to eq(assignee.name)
      expect(data["reporter"]).to eq(ticket.reporter.name)
      expect(data["reviewer"]).to eq(ticket.reviewer.name)
      expect(data["milestone"]).to eq(milestone.label)
      expect(data["platforms"]).to eq([ platform.label ])
    end

    it "feature: description presente, scenari e DoD vuoti, analisi tecnica e riferimenti opzionali null" do
      ticket = create(:ticket, :story, project:, organization:, assignee: nil, milestone: nil)

      get "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers

      data = response.parsed_body["data"]
      expect(data["description"]).to eq(ticket.description)
      expect(data["scenarios"]).to eq([])
      expect(data["conditions"]).to eq([])
      expect(data["technical_analysis"]).to be_nil
      expect(data["assignee"]).to be_nil
      expect(data["milestone"]).to be_nil
      expect(data["platforms"]).to eq([])
    end
  end

  describe "GET show per code umano (KEY-n)" do
    let!(:ticket) { create(:ticket, project:, organization:) }

    it "risolve il code → 200 con lo stesso ticket" do
      get "/cli/v1/projects/#{project.id}/tickets/#{ticket.code}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]["id"]).to eq(ticket.id)
    end

    it "case-insensitive (code minuscolo)" do
      get "/cli/v1/projects/#{project.id}/tickets/#{ticket.code.downcase}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]["id"]).to eq(ticket.id)
    end

    it "numero inesistente → 404" do
      get "/cli/v1/projects/#{project.id}/tickets/#{project.key}-999999", headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "code di un ALTRO progetto → 404 (mai lookup cross-progetto)" do
      other_project = create(:project, organization:)
      other = create(:ticket, project: other_project, organization:)

      get "/cli/v1/projects/#{project.id}/tickets/#{other.code}", headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "ref malformato (né UUID né code) → 404" do
      get "/cli/v1/projects/#{project.id}/tickets/garbage-ref", headers: headers
      expect(response).to have_http_status(:not_found)
    end

    it "update per code → 200 (stesso lookup dei sub-endpoint)" do
      put "/cli/v1/projects/#{project.id}/tickets/#{ticket.code}", headers: headers, params: {
        title: "Aggiornato via code", kind: "bug",
        scenarios_attributes: [ { step_given: "g", step_when: "w", step_then: "t", step_expected: "e" } ],
        status_id: ticket.status_id, priority_id: ticket.priority_id
      }

      expect(response).to have_http_status(:ok)
      expect(ticket.reload.title).to eq("Aggiornato via code")
    end
  end

  it "create → 201 con un bug valido (uno scenario BDD)" do
    status = create(:ticket_status, organization:)
    priority = create(:ticket_priority, organization:)

    expect do
      post "/cli/v1/projects/#{project.id}/tickets", headers: headers, params: {
        title: "Crash al login", kind: "bug",
        scenarios_attributes: [ { step_given: "utente loggato", step_when: "apre la dashboard",
                                  step_then: "errore 500", step_expected: "dashboard caricata" } ],
        status_id: status.id, priority_id: priority.id
      }
    end.to change(Ticketing::Ticket, :count).by(1)

    expect(response).to have_http_status(:created)
    expect(response.parsed_body["data"]["title"]).to eq("Crash al login")
  end

  describe "acceptance items as one list (CYRA-1318)" do
    let(:status) { create(:ticket_status, organization:) }
    let(:priority) { create(:ticket_priority, organization:) }

    def create_with(items)
      post "/cli/v1/projects/#{project.id}/tickets", headers:, as: :json, params: {
        title: "Link to the client area", kind: "task", status_id: status.id, priority_id: priority.id,
        acceptance_items: items
      }
      response.parsed_body.dig("data", "code")
    end

    it "creates the items in order, as text or as a case, with their codes" do
      code = create_with([ { format: "text", text: "Templates inspected" },
                           { format: "scenario", title: "Link present", step_given: "a client", step_expected: "sees the link" } ])

      expect(response).to have_http_status(:created)
      items = response.parsed_body.dig("data", "acceptance_items")
      expect(items.map { it.slice("code", "format") })
        .to eq([ { "code" => "AC-1", "format" => "text" }, { "code" => "AC-2", "format" => "scenario" } ])
      expect(code).to be_present
    end

    it "updates an item by code, keeps its code, and removes the items left out" do
      code = create_with([ { format: "text", text: "Templates inspected" }, { format: "text", text: "Old one" } ])

      patch "/cli/v1/projects/#{project.id}/tickets/#{code}", headers:, as: :json,
                                                              params: { title: "Link to the client area", status_id: status.id, priority_id: priority.id,
                                                                        acceptance_items: [ { code: "AC-1", text: "Templates inspected and listed" } ] }

      expect(response).to have_http_status(:ok), response.body
      items = response.parsed_body.dig("data", "acceptance_items")
      expect(items).to eq([ { "code" => "AC-1", "revision" => 2, "format" => "text", "text" => "Templates inspected and listed" } ])
    end

    it "refuses the one list and the old ones together" do
      create_with([ { format: "text", text: "A" } ])
      post "/cli/v1/projects/#{project.id}/tickets", headers:, as: :json, params: {
        title: "Mixed", status_id: status.id, priority_id: priority.id,
        acceptance_items: [ { format: "text", text: "A" } ], conditions_attributes: [ { text: "B" } ]
      }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "code")).to eq("R422-TICKET-024")
    end
  end

  it "create → 201 con scenari multipli, DoD e analisi tecnica (parità piena col web)" do
    status = create(:ticket_status, organization:)
    priority = create(:ticket_priority, organization:)

    post "/cli/v1/projects/#{project.id}/tickets", headers: headers, params: {
      title: "Checkout", kind: "bug", technical_analysis: "timeout gateway 30s",
      scenarios_attributes: [
        { title: "Happy", step_given: "loggato", step_when: "compra", step_then: "ok" },
        { title: "Errore", step_when: "compra", step_then: "500" }
      ],
      conditions_attributes: [ { text: "arriva la mail" } ],
      status_id: status.id, priority_id: priority.id
    }

    expect(response).to have_http_status(:created)
    ticket = Ticketing::Ticket.last
    expect(ticket.scenarios.map(&:title)).to eq([ "Happy", "Errore" ])
    expect(ticket.conditions.map(&:text)).to eq([ "arriva la mail" ])
    expect(ticket.technical_analysis).to eq("timeout gateway 30s")
    expect(response.parsed_body["data"]["scenarios"].size).to eq(2)
  end

  it "create → 201 con un bug da solo testo semplice (descrizione, nessuna clausola)" do
    status = create(:ticket_status, organization:)
    priority = create(:ticket_priority, organization:)

    expect do
      post "/cli/v1/projects/#{project.id}/tickets", headers: headers, params: {
        title: "Login rotto", kind: "bug", description: "La dashboard va in errore 500 dopo il login",
        status_id: status.id, priority_id: priority.id
      }
    end.to change(Ticketing::Ticket, :count).by(1)

    expect(response).to have_http_status(:created)
    expect(Ticketing::Ticket.last.description).to eq("La dashboard va in errore 500 dopo il login")
  end

  it "create con parent_id → aggancia l'epic e la espone nel serializer (id + code)" do
    status = create(:ticket_status, organization:)
    priority = create(:ticket_priority, organization:)
    epic = create(:ticket, :epic, organization:, project:, status:, priority:)

    post "/cli/v1/projects/#{project.id}/tickets", headers: headers, params: {
      title: "Pagamento con carta", kind: "story", description: "serve pagare con carta",
      status_id: status.id, priority_id: priority.id, parent_id: epic.id
    }

    expect(response).to have_http_status(:created)
    expect(response.parsed_body["data"]["parent_id"]).to eq(epic.id)
    expect(response.parsed_body["data"]["parent"]).to eq(epic.code)
  end

  it "update con parent_id vuoto → stacca il ticket dall'epic" do
    status = create(:ticket_status, organization:)
    priority = create(:ticket_priority, organization:)
    epic = create(:ticket, :epic, organization:, project:, status:, priority:)
    ticket = create(:ticket, :story, organization:, project:, parent: epic, status:, priority:)

    put "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers, params: {
      title: ticket.title, kind: "story", description: "corpo",
      status_id: status.id, priority_id: priority.id, parent_id: ""
    }

    expect(response).to have_http_status(:ok)
    expect(ticket.reload.parent).to be_nil
    expect(response.parsed_body["data"]["parent"]).to be_nil
  end

  it "create con kind legacy `feature` → 422 (taglio netto sui vecchi nomi)" do
    status = create(:ticket_status, organization:)
    priority = create(:ticket_priority, organization:)

    post "/cli/v1/projects/#{project.id}/tickets", headers: headers, params: {
      title: "Vecchio nome", kind: "feature", description: "corpo",
      status_id: status.id, priority_id: priority.id
    }

    expect(response).to have_http_status(:unprocessable_content)
  end

  it "create senza title → 422 R422-TICKET-001" do
    post "/cli/v1/projects/#{project.id}/tickets", headers: headers, params: { kind: "bug" }

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["error"]["code"]).to eq("R422-TICKET-001")
  end

  it "create con due_at → salva la scadenza e la espone nel serializer" do
    status = create(:ticket_status, organization:)
    priority = create(:ticket_priority, organization:)

    post "/cli/v1/projects/#{project.id}/tickets", headers: headers, params: {
      title: "Scadenza", kind: "bug", description: "va fatto entro",
      due_at: "2026-08-01T17:00", status_id: status.id, priority_id: priority.id
    }

    expect(response).to have_http_status(:created)
    expect(Ticketing::Ticket.last.due_at.strftime("%Y-%m-%d %H:%M")).to eq("2026-08-01 17:00")
    expect(response.parsed_body["data"]).to have_key("due_at")
  end

  it "ticket di un'altra org → 404 (anti-BOLA)" do
    other = create(:ticket, organization: create(:organization))
    get "/cli/v1/projects/#{other.project_id}/tickets/#{other.id}", headers: headers
    expect(response).to have_http_status(:not_found)
  end

  it "senza bearer → 401" do
    get "/cli/v1/projects/#{project.id}/tickets"
    expect(response).to have_http_status(:unauthorized)
  end

  describe "PUT update (gate tickets.edit)" do
    let!(:ticket) { create(:ticket, project:, organization:, title: "Vecchio") }

    it "owner aggiorna i campi del bug → 200 + dati nuovi" do
      put "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers, params: {
        title: "Nuovo titolo", kind: "bug",
        scenarios_attributes: [ { step_given: "g", step_when: "w", step_then: "t", step_expected: "e" } ],
        status_id: ticket.status_id, priority_id: ticket.priority_id
      }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]["title"]).to eq("Nuovo titolo")
      expect(ticket.reload.title).to eq("Nuovo titolo")
    end

    it "sostituisce gli scenari esistenti invece di accumularli (replace)" do
      t = create(:ticket, :with_scenarios, project:, organization:, scenarios_count: 2)
      put "/cli/v1/projects/#{project.id}/tickets/#{t.id}", headers: headers, params: {
        title: "Con nuovo scenario", kind: "bug",
        scenarios_attributes: [ { step_given: "unico", step_when: "w", step_then: "t" } ],
        status_id: t.status_id, priority_id: t.priority_id
      }

      expect(response).to have_http_status(:ok)
      expect(t.reload.scenarios.count).to eq(1)
      expect(t.scenarios.first.step_given).to eq("unico")
    end

    it "validazione fallita (titolo vuoto) → 422 R422-TICKET-002" do
      put "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers, params: {
        title: "", kind: "bug",
        scenarios_attributes: [ { step_given: "g", step_when: "w", step_then: "t", step_expected: "e" } ],
        status_id: ticket.status_id, priority_id: ticket.priority_id
      }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]["code"]).to eq("R422-TICKET-002")
    end

    it "ticket di un'altra org → 404 (anti-BOLA), set_project! fallisce prima del gate" do
      other = create(:ticket, organization: create(:organization))
      put "/cli/v1/projects/#{other.project_id}/tickets/#{other.id}", headers: headers, params: { title: "x" }
      expect(response).to have_http_status(:not_found)
    end

    it "ticket di un altro progetto della stessa org → 404 (scope progetto)" do
      other_project = create(:project, organization:)
      other_ticket = create(:ticket, project: other_project, organization:)
      put "/cli/v1/projects/#{project.id}/tickets/#{other_ticket.id}", headers: headers, params: { title: "x" }
      expect(response).to have_http_status(:not_found)
    end

    it "membro che vede il progetto ma senza tickets.edit → 403" do
      put "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: member_headers, params: { title: "x" }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("R403-CLIAUTH-002")
      expect(ticket.reload.title).to eq("Vecchio")
    end

    it "senza bearer → 401" do
      put "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", params: { title: "x" }
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "DELETE destroy (gate tickets.delete)" do
    let!(:ticket) { create(:ticket, project:, organization:) }

    it "preserves expired claims until the Mac has been reconciled" do
      ticket.update!(execution_destination: "puckies", execution_version: 1, execution_proposal_id: SecureRandom.uuid,
                     execution_claim_id: SecureRandom.uuid, execution_claim_until: 1.minute.ago)
      delete "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", params: { confirm: "1" }, headers: headers
      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body.dig("error", "code")).to eq("R409-QUEUE-009")
      expect(ticket.reload.execution_claim_id).to be_present
    end

    it "owner elimina → 204 e ticket rimosso" do
      delete "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", params: { confirm: "1" }, headers: headers

      expect(response).to have_http_status(:no_content)
      expect(Ticketing::Ticket.exists?(ticket.id)).to be(false)
    end

    it "ticket di un'altra org → 404 (anti-BOLA) e ticket invariato" do
      other = create(:ticket, organization: create(:organization))
      delete "/cli/v1/projects/#{other.project_id}/tickets/#{other.id}", headers: headers

      expect(response).to have_http_status(:not_found)
      expect(Ticketing::Ticket.exists?(other.id)).to be(true)
    end

    it "membro che vede il progetto ma senza tickets.delete → 403 e ticket invariato" do
      delete "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: member_headers

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("R403-CLIAUTH-002")
      expect(Ticketing::Ticket.exists?(ticket.id)).to be(true)
    end

    it "senza bearer → 401 e ticket invariato" do
      delete "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}"

      expect(response).to have_http_status(:unauthorized)
      expect(Ticketing::Ticket.exists?(ticket.id)).to be(true)
    end
  end

  describe "guidance risolta nel dettaglio (CYRA-74)" do
    let(:group) { create(:group, organization:) }
    let(:grouped_project) { create(:project, organization:, group:) }

    it "la show del ticket include references e procedures risolte del progetto, con origine" do
      ticket = create(:ticket, project: grouped_project, organization:)
      create(:guidance_reference, owner: organization, key: "org-repo")
      create(:guidance_reference, :path, owner: grouped_project, key: "proj-path")
      create(:guidance_procedure, owner: group, key: "setup", content: "Fai il setup")

      get "/cli/v1/projects/#{grouped_project.id}/tickets/#{ticket.id}", headers: headers

      guidance = response.parsed_body["data"]["guidance"]
      expect(guidance["references"].map { |r| r["key"] }).to contain_exactly("org-repo", "proj-path")
      expect(guidance["procedures"].map { |p| p["key"] }).to eq(%w[setup])
      expect(guidance["references"].find { |r| r["key"] == "proj-path" }["level"]).to eq("project")
    end

    it "una key ridefinita al progetto sostituisce quella dell'org nel payload del ticket" do
      ticket = create(:ticket, project:, organization:)
      create(:guidance_reference, owner: organization, key: "repo", location: "git@org")
      create(:guidance_reference, owner: project, key: "repo", location: "git@project")

      get "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers

      refs = response.parsed_body["data"]["guidance"]["references"]
      expect(refs.size).to eq(1)
      expect(refs.first["location"]).to eq("git@project")
    end

    it "la description del ticket resta invariata (la guidance non vi viene copiata)" do
      ticket = create(:ticket, project:, organization:, with_default_body: false, description: "Testo originale")
      create(:guidance_reference, owner: organization, key: "repo")

      get "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers

      expect(response.parsed_body["data"]["description"]).to eq("Testo originale")
    end

    it "l'index dei ticket non include la guidance (nessun costo né cambio di forma)" do
      create(:ticket, project:, organization:)

      get "/cli/v1/projects/#{project.id}/tickets", headers: headers

      expect(response.parsed_body["data"].first).not_to have_key("guidance")
    end
  end

  # CYRA-1420 — the detail says which queue filter holds the ticket, from the same rule the page reads.
  describe "queue hold reason in the detail (CYRA-1420)" do
    let!(:repository) { create(:github_repository, project:) }
    let!(:host) do
      service_account = Accounts::Service::Create.call(organization:, name: "Host SA", project_ids: [ project.id ]).value
      create(:agent_host, organization:, service_account:, last_heartbeat_at: Time.current,
                          repositories: [ project.key ], runtimes: [ { "name" => "claude", "present" => true } ])
    end

    def ready_ticket(phase = "triage")
      ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
      pronta_per!(ticket.agent_workflow, phase)
      ticket
    end

    def show_data(ticket)
      get "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers
      expect(response).to have_http_status(:ok)
      response.parsed_body["data"]
    end

    it "gives a held ticket the same reason code the page computes" do
      ticket = ready_ticket
      Ticketing::Question.create!(ticket:, author: account, body: "Which way?", blocking: true)
      page_reason = Agents::TicketQueues::HoldReason.call(ticket: ticket.reload)

      data = show_data(ticket)

      expect(page_reason).to eq(:blocking_question)
      expect(data["agent_hold_reason"]).to eq(page_reason.to_s)
    end

    it "gives the same reason through the lookup by id alone" do
      ticket = ready_ticket("planner")
      ticket.agent_workflow.update!(planned_at: Time.current)

      get "/cli/v1/tickets/#{ticket.id}", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("data", "agent_hold_reason")).to eq("plan_awaiting_approval")
    end

    it "keeps the key with a null value for a ticket the queue offers" do
      ticket = ready_ticket

      data = show_data(ticket)

      expect(Agents::TicketQueues::Candidates.new(project:, host:).relation.pluck(:id)).to include(ticket.id)
      expect(data).to have_key("agent_hold_reason")
      expect(data["agent_hold_reason"]).to be_nil
    end

    it "answers the full detail for an allowed ticket with no run yet" do
      ticket = create(:ticket, :agent_workable, organization:, project:)
      expect(ticket.agent_workflow).to be_nil

      data = show_data(ticket)

      expect(data["id"]).to eq(ticket.id)
      expect(data["code"]).to eq(ticket.code)
      expect(data["agent_hold_reason"]).to eq("no_run")
    end

    it "keeps the key null for a ticket that is not allowed" do
      ticket = create(:ticket, organization:, project:)

      data = show_data(ticket)

      expect(data).to have_key("agent_hold_reason")
      expect(data["agent_hold_reason"]).to be_nil
    end

    it "answers not found for a ticket of a project the caller does not see" do
      ticket = ready_ticket
      outsider = create(:account).tap { |a| create(:membership, account: a, organization:, role: :member) }
      outsider_secret = Accounts::ApiTokens::Issue.call(account: outsider, organization:, name: "CLI").value[:secret]
      outsider_headers = { "Authorization" => "Bearer #{outsider_secret}" }

      get "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: outsider_headers
      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include("agent_hold_reason")

      get "/cli/v1/tickets/#{ticket.id}", headers: outsider_headers
      expect(response).to have_http_status(:not_found)
      expect(response.body).not_to include("agent_hold_reason")
    end

    it "leaves the list without the field and without computing it" do
      ready_ticket
      expect(Agents::TicketQueues::HoldReason).not_to receive(:call)

      get "/cli/v1/projects/#{project.id}/tickets", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]).not_to be_empty
      expect(response.parsed_body["data"]).to all(satisfy { |row| !row.key?("agent_hold_reason") })
    end

    it "leaves create and update responses without the field" do
      status = create(:ticket_status, organization:)
      priority = create(:ticket_priority, organization:)
      expect(Agents::TicketQueues::HoldReason).not_to receive(:call)

      post "/cli/v1/projects/#{project.id}/tickets", headers: headers, params: {
        title: "Crash al login", kind: "bug",
        scenarios_attributes: [ { step_given: "g", step_when: "w", step_then: "t", step_expected: "e" } ],
        status_id: status.id, priority_id: priority.id
      }
      expect(response).to have_http_status(:created)
      expect(response.parsed_body["data"]).not_to have_key("agent_hold_reason")

      ticket = Ticketing::Ticket.find(response.parsed_body.dig("data", "id"))
      put "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers, params: {
        title: "Aggiornato", kind: "bug",
        scenarios_attributes: [ { step_given: "g", step_when: "w", step_then: "t", step_expected: "e" } ],
        status_id: status.id, priority_id: priority.id
      }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]).not_to have_key("agent_hold_reason")
    end
  end
end
