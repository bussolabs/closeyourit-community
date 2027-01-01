# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Member::Home::Approvals", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let(:project) { create(:project, organization: org) }

  before do
    create(:membership, account: owner, organization: org, role: :owner)
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def review_ticket(reviewer: owner, project: self.project, **attributes)
    create(:ticket, organization: org, project: project,
                    status: create(:ticket_status, :in_review, organization: org), reviewer: reviewer, **attributes)
  end

  def secret_request(project: self.project)
    create(:secret_change_request, organization: org, project:, requested_by: create(:account))
  end

  describe "GET index" do
    # CYRA-592 — senza `?item=` si guarda la plancia, non una richiesta aperta d'ufficio: con una
    # tabella su cui si sceglie dove guardare, aprirne una a caso deciderebbe al posto di chi guarda.
    it "mostra la plancia e non apre nessuna richiesta da sola" do
      ticket = review_ticket(title: "Da revisionare")
      sign_in(owner)

      get member_home_approvals_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('data-test="approvals-board"')
      expect(response.body).to include(ticket.code)
      expect(response.body).not_to include('data-test="approvals-detail"')
    end

    # CYRA-899 — the groups are the kinds of decision, each with its count and a header that opens
    # and closes; the project moved onto the row.
    it "groups rows by what the decision asks, with how many it holds" do
      allow_n_plus_one { 2.times { |i| review_ticket(title: "To review #{i}") } }
      secret_request
      sign_in(owner)

      get member_home_approvals_path

      doc = Nokogiri::HTML(response.body)
      expect(doc.css("[data-test='approvals-board-group']").size).to eq(2)
      expect(doc.at_css("[data-test='approvals-board-group-secret_change']")).to be_present
      expect(doc.at_css("[data-test='approvals-board-group-review']").text)
        .to include(I18n.t("member.approvals.filters.review"))
        .and include(I18n.t("member.approvals.board.group_count", count: 2))
    end

    # Il gruppo si apre e si chiude: l'intestazione è un bottone che dichiara di essere aperta, e le
    # sue righe sono agganciate a lui per sigla. Senza JS restano tutte visibili, che è il caso in
    # cui questa spec gira: qui si verifica che il filo ci sia.
    it "l'intestazione del progetto si può chiudere, e sa quali righe si porta dietro" do
      review_ticket(title: "Da revisionare")
      sign_in(owner)

      get member_home_approvals_path

      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("[data-test='approvals-board'] [data-controller~='ui--row-group']")).to be_present
      intestazione = doc.at_css("[data-test='approvals-board-group-review']")
      expect(intestazione["aria-expanded"]).to eq("true")
      expect(intestazione["data-ui--row-group-key-param"]).to eq("review")
      expect(doc.at_css("[data-test='approvals-board-row']")["data-row-group-key"]).to eq("review")
    end

    it "sceglie quante righe vedere per pagina" do
      allow_n_plus_one { 3.times { |i| review_ticket(title: "Ticket #{i}") } }
      sign_in(owner)

      get member_home_approvals_path(per: 2)

      doc = Nokogiri::HTML(response.body)
      expect(doc.css("[data-test='approvals-board-row']").size).to eq(2)
      expect(doc.at_css("[data-test='pagination-per-100']")).to be_present
    end

    it "sulla seconda pagina mostra le righe rimaste" do
      allow_n_plus_one { 3.times { |i| review_ticket(title: "Ticket #{i}") } }
      sign_in(owner)

      get member_home_approvals_path(per: 2, page: 2)

      expect(Nokogiri::HTML(response.body).css("[data-test='approvals-board-row']").size).to eq(1)
    end

    it "il pulsante della riga apre proprio quella richiesta" do
      ticket = review_ticket(title: "Da revisionare")
      sign_in(owner)

      get member_home_approvals_path

      pulsante = Nokogiri::HTML(response.body).at_css("[data-test='approvals-board-decide']")
      expect(pulsante["href"]).to eq(member_home_approvals_path(item: "review:#{ticket.id}"))
    end

    # He sees both tickets, through his place in the project: what is missing is missing because the decision
    # belongs to somebody else, not because the ticket is hidden from him. CYRA-592
    it "has only the decisions of who is looking, not every ticket in review he can see" do
      viewer = create(:account)
      create(:membership, account: viewer, organization: org, role: :member)
      create(:project_membership, account: viewer, project:)
      mine = review_ticket(reviewer: viewer, title: "Up to me")
      somebody_else = review_ticket(title: "Up to the owner")
      sign_in(viewer)

      get member_home_approvals_path

      expect(response.body).to include(mine.code)
      expect(response.body).not_to include(somebody_else.code)
    end

    # A rejection is history: back in review, the ticket asks for a new decision. CYRA-1512
    it "has again a ticket that was sent back once" do
      ticket = review_ticket
      create(:ticket_event, ticket:, actor: owner, action: "review_rejected", data: {})
      sign_in(owner)

      get member_home_approvals_path

      expect(response.body).to include(%(id="approvals-row-review-#{ticket.id}"))
    end

    # CYRA-303 — con decine di righe il tipo di richiesta era ripetuto identico su ognuna, mentre
    # codice e titolo del ticket — le sole informazioni che distinguono una riga dall'altra — stavano
    # in secondo piano. Ora la riga si apre con codice + titolo, e il tipo è un'etichetta breve.
    describe "gerarchia della riga (CYRA-303)" do
      it "ogni riga si apre con il codice del ticket e il suo titolo vero" do
        ticket = review_ticket(title: "Il salvataggio va in errore")
        sign_in(owner)

        get member_home_approvals_path

        cella = Nokogiri::HTML(response.body).at_css("[data-test='approvals-board-ticket']")
        expect(cella.text).to include(ticket.code)
        expect(cella.text).to include("Il salvataggio va in errore")
      end

      # CYRA-592 — the state is a column of its own, so it can be read from top to bottom.
      it "il tipo di richiesta sta nella sua colonna, non dentro il titolo" do
        review_ticket(title: "Il salvataggio va in errore")
        sign_in(owner)

        get member_home_approvals_path

        riga = Nokogiri::HTML(response.body).at_css("[data-test='approvals-board-row']")
        stato = riga.at_css("[data-test='approvals-board-state']")
        expect(stato.text.strip).to eq(I18n.t("member.approvals.filters.review"))
        expect(riga.at_css("[data-test='approvals-board-ticket']").text).not_to include(stato.text.strip)
      end
    end

    # CYRA-319 — il feed mescola le sigle di otto progetti senza dire a cosa corrispondano e senza
    # permettere di guardarne uno per volta: chi non ha creato quei progetti deve leggere tutto.
    describe "filtro per progetto (CYRA-319)" do
      let(:other_project) { create(:project, organization: org, name: "Presentforme", key: "PFRA") }

      # CYRA-899 — the groups are kinds of decision now, so the project key rides on the row, with
      # the full name on hover.
      it "shows the project key on the row, with the full name as its title" do
        review_ticket(title: "To review")
        sign_in(owner)

        get member_home_approvals_path

        chip = Nokogiri::HTML(response.body).at_css("[data-test='approvals-board-project']")
        expect(chip.text.strip).to eq(project.key)
        expect(chip["title"]).to eq(project.name)
      end

      it "filtrando per progetto restano solo le sue richieste" do
        mine = review_ticket(title: "Il mio", project: project)
        theirs = review_ticket(title: "Dell altro", project: other_project)
        sign_in(owner)

        get member_home_approvals_path(project: project.key)

        expect(response.body).to include(mine.code)
        expect(response.body).not_to include(theirs.code)
      end

      it "col filtro acceso il totale conta solo le richieste di quel progetto" do
        review_ticket(title: "Il mio", project: project)
        review_ticket(title: "Dell altro", project: other_project)
        sign_in(owner)

        get member_home_approvals_path(project: project.key)

        rows = Nokogiri::HTML(response.body).css("[data-test='approvals-board-row']")
        expect(rows.size).to eq(1)
      end

      # CYRA-651 — i progetti in coda stanno in un menu a tendina, non più in una fila di chip.
      it "mostra un menu a tendina coi progetti presenti in coda" do
        review_ticket(title: "Il mio", project: project)
        review_ticket(title: "Dell altro", project: other_project)
        sign_in(owner)

        get member_home_approvals_path

        select = Nokogiri::HTML(response.body).at_css("select[data-test='approvals-filter-project']")
        expect(select).to be_present
        expect(select.css("option").map { |option| option["value"] })
          .to include(project.key, other_project.key)
      end

      # CYRA-651 — with the filter on the queue holds that project alone. If the menu left, its field would leave
      # the form and the next choice of a state would widen the queue without saying so.
      it "il menu dei progetti resta anche quando ne è rimasto uno solo, perché è il filtro acceso" do
        review_ticket(title: "Il mio", project: project)
        review_ticket(title: "Dell altro", project: other_project)
        sign_in(owner)

        get member_home_approvals_path(project: project.key)

        select = Nokogiri::HTML(response.body).at_css("select[data-test='approvals-filter-project']")
        expect(select).to be_present
        expect(select["name"]).to eq("project")
      end

      it "il filtro resta nell indirizzo e resta scelto nel menu, così il link si condivide" do
        review_ticket(title: "Il mio", project: project)
        review_ticket(title: "Dell altro", project: other_project)
        sign_in(owner)

        get member_home_approvals_path(project: project.key)

        select = Nokogiri::HTML(response.body).at_css("select[data-test='approvals-filter-project']")
        expect(select.at_css("option[selected]")["value"]).to eq(project.key)
      end

      it "una sigla inventata vale come nessun filtro, non come coda vuota" do
        ticket = review_ticket(title: "Il mio", project: project)
        sign_in(owner)

        get member_home_approvals_path(project: "ZZZZ")

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(ticket.code)
      end

      # CYRA-790 — con la coda più lunga di quanto la pagina ne renda, il progetto che occupava il
      # taglio faceva sparire gli altri dal menu e il loro filtro veniva ignorato: si riapriva la
      # coda intera proprio sul lavoro che restava nascosto.
      context "quando la coda supera quanto la pagina ne rende" do
        before { stub_const("Member::Home::ApprovalsController::BOARD_LIMIT", 1) }

        it "il progetto oltre il taglio resta nel menu" do
          # Fixture bulk nel setup: la numerazione dei ticket prende un lock per progetto, non è un
          # N+1 di produzione.
          allow_n_plus_one do
            2.times { |i| review_ticket(title: "Il mio #{i}", project: project) }
            review_ticket(title: "Dell altro", project: other_project)
          end
          sign_in(owner)

          get member_home_approvals_path

          select = Nokogiri::HTML(response.body).at_css("select[data-test='approvals-filter-project']")
          expect(select.css("option").map { |option| option["value"] })
            .to include(project.key, other_project.key)
        end

        it "filtrando per quel progetto si vedono le sue richieste, non la coda intera" do
          atteso = allow_n_plus_one do
            2.times { |i| review_ticket(title: "Il mio #{i}", project: project) }
            review_ticket(title: "Dell altro", project: other_project)
          end
          sign_in(owner)

          get member_home_approvals_path(project: other_project.key)

          expect(response.body).to include(atteso.code)
          rows = Nokogiri::HTML(response.body).css("[data-test='approvals-board-row']")
          expect(rows.size).to eq(1)
        end
      end
    end

    it "senza niente in coda mostra lo stato vuoto" do
      sign_in(owner)

      get member_home_approvals_path

      expect(response.body).to include('data-test="approvals-empty"')
      expect(response.body).not_to include('data-test="approvals-decision"')
    end

    it "apre la card indicata dal link condiviso" do
      review_ticket(title: "Prima")
      seconda = review_ticket(title: "Seconda")
      sign_in(owner)

      get member_home_approvals_path(item: "review:#{seconda.id}")

      expect(response.body).to include(seconda.code)
      expect(response.body).to include("aria-current=\"page\"")
    end

    # CYRA-325 — non più 404: la coda si carica e il messaggio è quello generico. Anti-BOLA
    # invariato — di un ticket che non mi compete non trapela niente, nemmeno il codice, e la
    # risposta è indistinguibile da quella per una richiesta mai esistita.
    it "una card che non mi compete non rivela niente (anti-BOLA)" do
      altrove = create(:project, organization: create(:organization))
      ticket = create(:ticket, organization: altrove.organization, project: altrove)
      sign_in(owner)

      get member_home_approvals_path(item: "review:#{ticket.id}")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("member.approvals.settled.gone"))
      expect(response.body).not_to include(ticket.code)
      expect(response.body).not_to include(ticket.title)
    end

    # The N+1 guard (Prosopite) is on in every request spec and raises by itself: it only needs more rows than one.
    it "loads a board with several rows without a query per row" do
      allow_n_plus_one do
        3.times { |i| create(:ticket_report, ticket: review_ticket(title: "Ticket #{i}"), organization: org, body: "Done.") }
      end
      sign_in(owner)

      get member_home_approvals_path

      expect(response.body.scan('data-test="approvals-board-row"').size).to eq(3)
    end
  end

  # Bookmarks, messages and a remembered filter still carry what the machines had. They open the list with the work
  # in it, never an error and never an empty page. CYRA-1512
  describe "addresses that no longer mean anything" do
    { "the other list" => { view: "in_flight" },
      "its older address" => { state: "retrying" },
      "the plans to approve" => { state: "awaiting_approval" },
      "the work of a machine" => { state: "awaiting_autopilot_approval" },
      "the stopped work" => { state: "review_blocked" },
      "the questions of a machine" => { state: "clarification" },
      "one step" => { phase: "to_review" },
      "one machine" => { agent_id: "0d5a0a4e-6f0e-4a57-9c3a-3b1f0f2f7f11" },
      "one machine and one step of a project" => { agent_id: "0d5a0a4e-6f0e-4a57-9c3a-3b1f0f2f7f11", phase: "nonsense" } }.each do |name, query|
      it "opens the whole list for #{name}" do
        ticket = review_ticket
        sign_in(owner)

        get member_home_approvals_path(**query)

        expect(response).to have_http_status(:ok)
        rows = Nokogiri::HTML(response.body).css("[data-test='approvals-board-row']")
        expect(rows.map { |row| row["id"] }).to eq([ "approvals-row-review-#{ticket.id}" ])
      end
    end
  end

  # CYRA-557 — la scheda mostrava descrizione, analisi tecnica e criteri di accettazione, cioè tutto
  # ciò che era stato scritto prima che il lavoro cominciasse, e poi offriva Approva e Respingi. Cosa
  # fosse stato consegnato non compariva da nessuna parte: si approvava sulla fiducia.
  describe "il resoconto del lavoro nella scheda" do
    it "chi deve decidere legge il resoconto senza uscire dalla coda" do
      ticket = review_ticket(title: "Da revisionare")
      create(:ticket_report, ticket:, organization: org, body: "Ho corretto il salvataggio e aggiunto i test.")
      sign_in(owner)

      get member_home_approvals_path(item: "review:#{ticket.id}")

      expect(response.body).to include('data-test="approvals-detail-report"')
      expect(response.body).to include("Ho corretto il salvataggio e aggiunto i test.")
      expect(response.body).to include(I18n.t("member.approvals.delivered.title"))
    end

    it "senza resoconto lo dichiara, invece di lasciare il posto vuoto" do
      ticket = review_ticket(title: "Da revisionare")
      sign_in(owner)

      get member_home_approvals_path(item: "review:#{ticket.id}")

      expect(response.body).to include('data-test="approvals-detail-report-none"')
      expect(response.body).to include(I18n.t("member.approvals.delivered.none"))
    end
  end

  # CYRA-290 — la riga di filtri sopra la coda: si accende uno stato alla volta e ci si lavora dentro.
  describe "filtri per stato" do
    it "keeps only the rows of the chosen state, which stays chosen in the menu" do
      review_ticket(title: "To review")
      request = secret_request
      sign_in(owner)

      get member_home_approvals_path(state: "secret_change")

      doc = Nokogiri::HTML(response.body)
      expect(doc.css("[data-test='approvals-board-row']").map { |row| row["id"] })
        .to eq([ "approvals-row-secret_change-#{request.id}" ])
      expect(doc.at_css("select[data-test='approvals-filter-state'] option[selected]")["value"]).to eq("secret_change")
    end

    # Le voci a zero si nascondono, ma non quella accesa: sparirebbe da sotto le dita appena smaltisci
    # l'ultima riga di quello stato, e resteresti col filtro attivo senza il modo di spegnerlo.
    it "la voce accesa resta nel menu anche quando lo stato si è svuotato" do
      review_ticket
      sign_in(owner)

      get member_home_approvals_path(state: "secret_change")

      stato = Nokogiri::HTML(response.body).at_css("select[data-test='approvals-filter-state']")
      expect(stato.at_css("option[selected]")["value"]).to eq("secret_change")
      expect(response.body).to include('data-test="approvals-board-empty"')
      expect(response.body).not_to include('data-test="approvals-board-row"')
      # CYRA-1194 — the notice names the filter and says what it hides, with the menu number.
      avviso = Nokogiri::HTML(response.body).at_css("[data-test='approvals-board-empty']")
      expect(avviso.text).to include("«#{I18n.t('member.approvals.filters.secret_change')}»")
      expect(avviso.text).to include(I18n.t("member.approvals.filters.hidden.awaiting", count: 1))
      expect(avviso.at_css("[data-test='approvals-board-reset']")["href"])
        .to eq(member_home_approvals_path(RememberableFilters::MARKER_PARAM => 1))
    end

    # CYRA-1194 — what the empty filter hides, from the outside.
    describe "il filtro che svuota la plancia" do
      def doc = Nokogiri::HTML(response.body)
      def avviso = doc.at_css("[data-test='approvals-board-empty']")

      it "il numero è quello del menu, e le voci in attesa di altri si contano a parte" do
        review_ticket
        chiesto = review_ticket
        comment = chiesto.comments.create!(body: "Serve un chiarimento", author: owner)
        Ticketing::Event.create!(organization: org, ticket: chiesto, actor: owner, actor_name: owner.name,
                                 action: Home::Approvals::Decide::ASK_ACTION, data: { "comment_id" => comment.id })
        sign_in(owner)

        get member_home_approvals_path(state: "secret_change")

        menu = Home::Approvals::Queue.awaiting_count(account: owner, organization: org,
                                                     visible_projects: Projects::Project.where(organization_id: org.id),
                                                     visible_tickets: Ticketing::Ticket.where(project_id: org.projects.select(:id)))
        expect(menu).to eq(1)
        expect(avviso.text).to include(I18n.t("member.approvals.filters.hidden.awaiting", count: 1))
        expect(avviso.text).to include(I18n.t("member.approvals.filters.hidden.others", count: 1))
      end

      it "azzerato, il filtro ricordato non torna riaprendo dal menu" do
        ticket = review_ticket
        sign_in(owner)
        get member_home_approvals_path(state: "secret_change")

        get member_home_approvals_path
        expect(response).to redirect_to(member_home_approvals_path(state: "secret_change"))

        follow_redirect!
        get avviso.at_css("[data-test='approvals-board-reset']")["href"]
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(ticket.code)

        get member_home_approvals_path
        expect(response).to have_http_status(:ok)
        expect(response.body).to include(ticket.code)
        expect(response.body).not_to include('data-test="approvals-board-empty"')
      end

      it "un progetto senza decisioni non dice che la coda è vuota" do
        review_ticket
        quieto = create(:project, organization: org, name: "Quieto", key: "QUIE")
        sign_in(owner)

        get member_home_approvals_path(project: quieto.key)

        expect(response.body).not_to include('data-test="approvals-empty"')
        expect(avviso.text).to include("«QUIE · Quieto»")
        expect(avviso.text).to include(I18n.t("member.approvals.filters.hidden.awaiting", count: 1))
      end

      it "con la coda davvero vuota dice che non c'è niente da decidere, senza avvisi sul filtro" do
        sign_in(owner)

        get member_home_approvals_path(state: "secret_change")

        expect(response.body).to include('data-test="approvals-empty"')
        expect(response.body).not_to include('data-test="approvals-board-empty"')
      end

      it "in inglese avviso e pulsante sono in inglese, con lo stesso numero" do
        owner.update!(locale: "en")
        review_ticket
        sign_in(owner)

        get member_home_approvals_path(state: "secret_change")

        expect(avviso.text).to include(I18n.t("member.approvals.filters.hidden.awaiting", count: 1, locale: :en))
        expect(avviso.at_css("[data-test='approvals-board-reset']").text)
          .to include(I18n.t("member.approvals.filters.hidden.reset", locale: :en))
      end
    end

    it "uno stato inventato vale come «Tutte»" do
      review_ticket
      sign_in(owner)

      get member_home_approvals_path(state: "piano-a-caso")

      expect(response).to have_http_status(:ok)
      expect(response.body.scan('data-test="approvals-board-row"').size).to eq(1)
    end
  end

  describe "POST decision" do
    it "accetta e apre da sola la card successiva" do
      create(:ticket_status, :done, organization: org)
      prima = review_ticket(title: "Prima")
      prima.update_column(:updated_at, 1.year.ago)
      seconda = review_ticket(title: "Seconda")
      sign_in(owner)

      post member_home_approvals_decision_path, params: { item: "review:#{prima.id}", decision: "approve" }

      expect(response).to redirect_to(member_home_approvals_path(item: "review:#{seconda.id}"))
      expect(prima.reload.status.category).to eq("done")
    end

    it "svuotata la pila redirige alla pagina senza card" do
      create(:ticket_status, :done, organization: org)
      ticket = review_ticket
      sign_in(owner)

      post member_home_approvals_decision_path, params: { item: "review:#{ticket.id}", decision: "approve" }

      expect(response).to redirect_to(member_home_approvals_path)
    end

    it "senza motivo il rifiuto torna indietro con l'avviso" do
      ticket = review_ticket
      sign_in(owner)

      post member_home_approvals_decision_path, params: { item: "review:#{ticket.id}", decision: "reject" }

      expect(response).to redirect_to(member_home_approvals_path)
      expect(flash[:alert]).to be_present
      expect(ticket.reload.status.review_gate?).to be(true)
    end

    it "la nota dell'accettazione diventa un commento del ticket" do
      create(:ticket_status, :done, organization: org)
      ticket = review_ticket
      sign_in(owner)

      post member_home_approvals_decision_path,
           params: { item: "review:#{ticket.id}", decision: "approve", text: "Occhio al deploy" }

      expect(ticket.comments.pluck(:body)).to include("Occhio al deploy")
    end

    # CYRA-290 — the filter survives the decision: the next request has the same state, not the first of the pile.
    it "col filtro acceso apre la successiva dello stesso stato e lo tiene acceso" do
      create(:ticket_status, :done, organization: org)
      recente = review_ticket(title: "Review recente")
      recente.update_column(:updated_at, 1.hour.ago)
      prima = review_ticket(title: "Prima")
      prima.update_column(:updated_at, 1.year.ago)
      seconda = review_ticket(title: "Seconda")
      seconda.update_column(:updated_at, 6.months.ago)
      sign_in(owner)

      post member_home_approvals_decision_path(state: "review"),
           params: { item: "review:#{prima.id}", decision: "approve" }

      expect(response).to redirect_to(member_home_approvals_path(item: "review:#{seconda.id}", state: "review"))
    end

    it "col filtro acceso un errore riporta alla pagina filtrata" do
      ticket = review_ticket
      sign_in(owner)

      post member_home_approvals_decision_path(state: "review"),
           params: { item: "review:#{ticket.id}", decision: "reject" }

      expect(response).to redirect_to(member_home_approvals_path(state: "review"))
      expect(flash[:alert]).to be_present
    end

    # CYRA-655 — chi decide dalla home ci deve tornare, e `return_to` non deve poter diventare una
    # porta verso fuori: è confrontato con l'unico valore ammesso, non interpretato.
    describe "il ritorno in home" do
      it "riporta in home chi ha deciso da lì" do
        create(:ticket_status, :done, organization: org)
        ticket = review_ticket
        sign_in(owner)

        post member_home_approvals_decision_path(return_to: "home"),
             params: { item: "review:#{ticket.id}", decision: "approve" }

        expect(response).to redirect_to(root_path)
      end

      it "resta sulla plancia se il valore non è quello ammesso" do
        create(:ticket_status, :done, organization: org)
        prima = review_ticket(title: "Prima")
        prima.update_column(:updated_at, 1.year.ago)
        seconda = review_ticket(title: "Seconda")
        seconda.update_column(:updated_at, 6.months.ago)
        sign_in(owner)

        post member_home_approvals_decision_path(return_to: "casa"),
             params: { item: "review:#{prima.id}", decision: "approve" }

        expect(response).to redirect_to(member_home_approvals_path(item: "review:#{seconda.id}"))
      end

      it "non manda mai fuori dal sito, nemmeno con un indirizzo intero" do
        create(:ticket_status, :done, organization: org)
        ticket = review_ticket
        sign_in(owner)

        post member_home_approvals_decision_path(return_to: "https://esempio.example/rubato"),
             params: { item: "review:#{ticket.id}", decision: "approve" }

        expect(response).to redirect_to(member_home_approvals_path)
      end

      it "riporta in home anche quando la decisione non passa" do
        ticket = review_ticket
        sign_in(owner)

        post member_home_approvals_decision_path(return_to: "home"),
             params: { item: "review:#{ticket.id}", decision: "reject" }

        expect(response).to redirect_to(root_path)
        expect(flash[:alert]).to be_present
      end
    end

    it "rifiuta una decisione su una card che non mi compete" do
      altrove = create(:project, organization: create(:organization))
      ticket = create(:ticket, organization: altrove.organization, project: altrove)
      sign_in(owner)

      post member_home_approvals_decision_path, params: { item: "review:#{ticket.id}", decision: "approve" }

      expect(response).to redirect_to(member_home_approvals_path)
      expect(flash[:alert]).to be_present
    end
  end

  # CYRA-284 — l'accettazione in blocco delle card spuntate nella coda.
  describe "POST bulk" do
    it "non autenticato → redirect al login" do
      post member_home_approvals_bulk_path, params: { keys: [] }

      expect(response).to redirect_to(login_path)
    end

    it "accetta tutte le card selezionate e torna alla pila senza card aperta" do
      create(:ticket_status, :done, organization: org)
      primo = review_ticket
      secondo = review_ticket
      sign_in(owner)

      post member_home_approvals_bulk_path, params: { keys: [ "review:#{primo.id}", "review:#{secondo.id}" ] }

      expect(response).to redirect_to(member_home_approvals_path)
      expect(flash[:notice]).to be_present
      expect(primo.reload.status.category).to eq("done")
      expect(secondo.reload.status.category).to eq("done")
    end

    # CYRA-290 — filtrare e poi accettare in blocco è la coppia che rende veloce la pagina: dopo la
    # sforbiciata si torna nello stesso stato, pronti per il gruppo successivo.
    it "col filtro acceso torna alla pila filtrata" do
      create(:ticket_status, :done, organization: org)
      ticket = review_ticket
      sign_in(owner)

      post member_home_approvals_bulk_path(state: "review"), params: { keys: [ "review:#{ticket.id}" ] }

      expect(response).to redirect_to(member_home_approvals_path(state: "review"))
      expect(flash[:notice]).to be_present
    end

    # Anti-BOLA: una chiave che non mi compete non è un errore, è una riga che non esiste — viene
    # scartata in silenzio e il record resta com'era.
    it "scarta le chiavi fuori dagli scope visibili" do
      create(:ticket_status, :done, organization: org)
      mia = review_ticket
      altrove = create(:project, organization: create(:organization))
      altrui = create(:ticket, organization: altrove.organization, project: altrove,
                               status: create(:ticket_status, :in_review, organization: altrove.organization))
      sign_in(owner)

      post member_home_approvals_bulk_path, params: { keys: [ "review:#{mia.id}", "review:#{altrui.id}" ] }

      expect(mia.reload.status.category).to eq("done")
      expect(altrui.reload.status.review_gate?).to be(true)
    end

    # CYRA-1048 — the selection is resolved with one read per family, not one per card. Two cards were
    # not enough to see the repetition (Rails 8.1.3 only reported it from the third card on), so these
    # use more. Only the approval of each single card may repeat its queries: see spec/support/prosopite.rb.
    [ 3, 5 ].each do |count|
      it "approves #{count} review cards without reading each one again" do
        create(:ticket_status, :done, organization: org)
        tickets = allow_n_plus_one { Array.new(count) { review_ticket } }
        sign_in(owner)

        post member_home_approvals_bulk_path, params: { keys: tickets.map { |ticket| "review:#{ticket.id}" } }

        expect(response).to redirect_to(member_home_approvals_path)
        expect(flash[:notice]).to be_present
        expect(Ticketing::Ticket.where(id: tickets).includes(:status).map { |ticket| ticket.status.category }.uniq)
          .to eq([ "done" ])
      end
    end

    it "senza nessuna selezione avvisa e non fa nulla" do
      ticket = review_ticket
      sign_in(owner)

      post member_home_approvals_bulk_path, params: { keys: [] }

      expect(response).to redirect_to(member_home_approvals_path)
      expect(flash[:alert]).to be_present
      expect(ticket.reload.status.review_gate?).to be(true)
    end

    # CYRA-289 — in produzione una card che sollevava faceva finire l'intera richiesta in 500, con le
    # precedenti già accettate e nessun modo di sapere quali. Il resoconto deve arrivare comunque.
    it "una card che solleva non manda la pagina in errore: le altre passano e l'esito si legge" do
      create(:ticket_status, :done, organization: org)
      buono = review_ticket
      rotto = review_ticket
      allow(Home::Approvals::Decide).to receive(:call).and_call_original
      allow(Home::Approvals::Decide).to receive(:call).with(hash_including(key: "review:#{rotto.id}"))
                                                     .and_raise(ActiveRecord::StatementTimeout, "database is locked")
      sign_in(owner)

      post member_home_approvals_bulk_path, params: { keys: [ "review:#{rotto.id}", "review:#{buono.id}" ] }

      expect(response).to redirect_to(member_home_approvals_path)
      expect(flash[:alert]).to be_present
      expect(flash[:alert]).not_to include("database is locked")
      expect(buono.reload.status.category).to eq("done")
      expect(rotto.reload.status.review_gate?).to be(true)
    end
  end

  # CYRA-325 — il link a una richiesta è condivisibile: se nel frattempo è stata decisa, prima
  # compariva il 404 di sistema (inglese, senza menu) al posto della coda.
  describe "link a una richiesta che non è più in coda" do
    it "still opens the queue and says it was already decided, by whom and when" do
      create(:ticket_status, :done, organization: org)
      decided = review_ticket
      Ticketing::ApproveReview.call(organization: org, ticket: decided, actor: owner)
      waiting = review_ticket
      sign_in(owner)

      get member_home_approvals_path(item: "review:#{decided.id}")

      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("[data-test='approvals-settled']").text).to include(owner.name, decided.code)
      expect(doc.at_css("[data-test='approvals-board']").text).to include(waiting.code)
    end

    it "keeps the page full for a request that never existed" do
      waiting = review_ticket
      sign_in(owner)

      get member_home_approvals_path(item: "review:#{SecureRandom.uuid}")

      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("[data-test='approvals-settled']").text).to include(I18n.t("member.approvals.settled.gone"))
      expect(doc.at_css("[data-test='approvals-board']").text).to include(waiting.code)
    end

    # CYRA-998 — a passing notice, so it is a toast like the others, not a bar over the page.
    it "shows the settled notice as a toast in the bottom-right stack" do
      sign_in(owner)

      get member_home_approvals_path(item: "review:#{SecureRandom.uuid}")

      page = Nokogiri::HTML(response.body)
      expect(page.at_css("[data-test='flash-container'] [data-test='approvals-settled']")).to be_present
      expect(page.css("[data-test='approvals-settled']").size).to eq(1)
    end

    it "una chiave malformata non manda in errore" do
      sign_in(owner)

      get member_home_approvals_path(item: "non-una-chiave")

      expect(response).to have_http_status(:ok)
    end
  end

  # CYRA-863 — sulla plancia le revisioni senza resoconto si riconoscono e si smaltiscono in blocco.
  describe "revisioni senza resoconto sulla plancia" do
    it "porta il segno solo la revisione senza un lavoro consegnato" do
      bare = review_ticket(title: "Senza verbale")
      reported = review_ticket(title: "Con verbale")
      create(:ticket_report, ticket: reported, organization: org, body: "Fatto.")
      rejected = review_ticket(title: "Solo rifiuto")
      create(:ticket_report, ticket: rejected, organization: org, body: "Non va.", source: :review_rejection)
      sign_in(owner)

      get member_home_approvals_path

      html = Nokogiri::HTML(response.body)
      expect(html.at_css("[data-test='approvals-no-report-#{bare.id}']")).to be_present
      expect(html.at_css("[data-test='approvals-no-report-#{rejected.id}']")).to be_present
      expect(html.at_css("[data-test='approvals-no-report-#{reported.id}']")).to be_nil
    end
  end

  # CYRA-899 — the board as a place to work the queue: approve from the row, a preview without leaving the page,
  # a coloured wait, keyboard shortcuts.
  describe "working the board" do
    def doc = Nokogiri::HTML(response.body)

    # CYRA-998 — the wait is a column of its own, and it sorts the rows inside each group.
    describe "the wait column" do
      def rows = doc.css("[data-test='approvals-board-row']").map { |row| row["id"].delete_prefix("approvals-row-review-") }

      let!(:tickets) do
        allow_n_plus_one do
          { 3.days.ago => "Oldest", 1.hour.ago => "Newest", 1.day.ago => "Middle" }.to_h do |waiting_since, title|
            [ title, review_ticket(title:).tap { |ticket| ticket.update_column(:updated_at, waiting_since) } ]
          end
        end
      end

      def ids(*titles) = tickets.values_at(*titles).map(&:id)

      it "sorts by the longest wait, and the other way round when asked" do
        sign_in(owner)

        get member_home_approvals_path(sort: "-wait")
        expect(rows).to eq(ids("Oldest", "Middle", "Newest"))

        get member_home_approvals_path(sort: "wait")
        expect(rows).to eq(ids("Newest", "Middle", "Oldest"))
      end

      it "ignores an unknown sort key" do
        sign_in(owner)

        get member_home_approvals_path(sort: "drop table")

        expect(response).to have_http_status(:ok)
        expect(rows).to eq(ids("Oldest", "Middle", "Newest"))
      end
    end

    it "offers Approve on the row only where approving in bulk is allowed" do
      ticket = review_ticket(title: "To review")
      sign_in(owner)

      get member_home_approvals_path

      button = doc.at_css("[data-test='approvals-row-approve']")
      expect(button["name"]).to eq("keys[]")
      expect(button["value"]).to eq("review:#{ticket.id}")
      form = doc.at_css("form##{button['form']}")
      expect(form["action"]).to eq(member_home_approvals_bulk_path)
    end

    it "approving from the row approves that row alone" do
      create(:ticket_status, :done, organization: org)
      chosen = review_ticket
      other = review_ticket
      sign_in(owner)

      post member_home_approvals_bulk_path, params: { keys: [ "review:#{chosen.id}" ] }

      expect(chosen.reload.status.category).to eq("done")
      expect(other.reload.status.category).not_to eq("done")
    end

    # The reviewer without the right to edit the ticket reads the card and may ask, but cannot decide.
    it "has no Approve on a row that cannot be approved in bulk" do
      reviewer = create(:account)
      create(:membership, account: reviewer, organization: org, role: :member)
      create(:project_membership, account: reviewer, project:)
      review_ticket(reviewer:)
      sign_in(reviewer)

      get member_home_approvals_path

      expect(doc.at_css("[data-test='approvals-board-row']")).to be_present
      expect(doc.at_css("[data-test='approvals-row-approve']")).to be_nil
      expect(doc.at_css("input[name='keys[]']")).to be_nil
    end

    it "every row carries a hidden preview that loads lazily" do
      ticket = review_ticket(title: "To review")
      sign_in(owner)

      get member_home_approvals_path

      frame = doc.at_css("[data-test='approvals-row-preview'] turbo-frame")
      expect(frame["src"]).to eq(member_home_approvals_item_preview_path(kind: "review", id: ticket.id))
      expect(frame["loading"]).to eq("lazy")
      expect(doc.at_css("[data-test='approvals-row-preview']")["hidden"]).not_to be_nil
    end

    it "the preview shows the request inside its frame" do
      ticket = review_ticket(title: "Rework the invoices")
      sign_in(owner)

      get member_home_approvals_item_preview_path(kind: "review", id: ticket.id)

      expect(response).to have_http_status(:ok)
      frame = doc.at_css("turbo-frame#approvals-preview-review-#{ticket.id}")
      expect(frame.text).to include("Rework the invoices")
    end

    it "the preview of a request out of my scope does not exist" do
      elsewhere = create(:project, organization: create(:organization))
      foreign = create(:ticket, organization: elsewhere.organization, project: elsewhere,
                                status: create(:ticket_status, :in_review, organization: elsewhere.organization))
      sign_in(owner)

      get member_home_approvals_item_preview_path(kind: "review", id: foreign.id)

      expect(response).to have_http_status(:not_found)
    end

    it "paints the wait red after two days" do
      ticket = review_ticket
      ticket.update_column(:updated_at, 3.days.ago)
      sign_in(owner)

      get member_home_approvals_path

      expect(doc.at_css("[data-test='approvals-board-wait']")["class"]).to include("text-red-600")
    end

    # CYRA-1059 — row actions run without reloading the board: the answer removes the row by its id.
    describe "row actions without reloading" do
      let(:stream) { { "Accept" => "text/vnd.turbo-stream.html, text/html" } }

      it "gives every row and its preview an id the answer can target" do
        ticket = review_ticket
        sign_in(owner)

        get member_home_approvals_path

        expect(doc.at_css("tr[data-test='approvals-board-row']")["id"]).to eq("approvals-row-review-#{ticket.id}")
        expect(doc.at_css("tr[data-test='approvals-row-preview']")["id"]).to eq("approvals-row-review-#{ticket.id}-preview")
        expect(doc.at_css("[data-controller~='approvals-row-actions']")).to be_present
      end

      it "hands the script both wordings of a group's count, so it can lower it after a row goes" do
        review_ticket
        sign_in(owner)

        get member_home_approvals_path

        board = doc.at_css("[data-controller~='approvals-row-actions']")
        labels = JSON.parse(board["data-approvals-row-actions-count-labels-value"])
        expect(labels).to eq("one" => "1 row", "other" => "%{count} rows")
        expect(doc.at_css("tr[data-row-group-header] span[data-row-group-count]")).to be_present
      end

      it "approving from the row answers with a stream that removes the row and says so" do
        create(:ticket_status, :done, organization: org)
        ticket = review_ticket
        sign_in(owner)

        post member_home_approvals_bulk_path, params: { keys: [ "review:#{ticket.id}" ], from_row: "1" }, headers: stream

        expect(response.media_type).to eq("text/vnd.turbo-stream.html")
        expect(response.body).to include('action="remove" target="approvals-row-review-%s"' % ticket.id)
        expect(response.body).to include('action="remove" target="approvals-row-review-%s-preview"' % ticket.id)
        expect(response.body).to include('action="replace" target="flash-container"')
        expect(response.body).to include(I18n.t("member.approvals.bulk.done", count: 1))
        expect(ticket.reload.status.category).to eq("done")
      end

      it "keeps the row and shows why when the approval is refused" do
        sign_in(owner)

        post member_home_approvals_bulk_path, params: { keys: [], from_row: "1" }, headers: stream

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).not_to include('action="remove"')
        expect(response.body).to include('action="replace" target="flash-container"')
      end

      it "puts the header count in a frame of its own that reloads alone" do
        review_ticket
        sign_in(owner)

        get member_home_approvals_path

        frame = doc.at_css("turbo-frame#approvals-counts")
        expect(frame["target"]).to eq("_top")
        expect(frame.at_css("[data-test='approvals-count-total']").text).to include("1")

        get member_home_approvals_path, headers: { "Turbo-Frame" => "approvals-counts" }

        expect(doc.at_css("turbo-frame#approvals-counts [data-test='approvals-count-total']").text).to include("1")
        expect(response.body).not_to include("<body")
      end
    end

    it "wires the keyboard shortcuts and lists them in the shortcut help" do
      review_ticket
      sign_in(owner)

      get member_home_approvals_path

      board = doc.at_css("[data-controller~='approvals-board-keys']")
      expect(board).to be_present
      keys = JSON.parse(board["data-keyboard-doc"]).map { |entry| entry["keys"] }
      expect(keys).to include("j", "k", "Enter", "a", "x")
    end
  end

  # CYRA-904 — a lighter board: the decision stays on screen and nothing is said twice.
  describe "lighter board" do
    def doc = Nokogiri::HTML(response.body)

    # CYRA-998 — the wait moved back to a column of its own, so the rows can be sorted by it.
    it "puts the wait in a sortable column of its own, not next to the ticket title" do
      review_ticket(title: "Waiting review")
      sign_in(owner)

      get member_home_approvals_path

      expect(doc.at_css("th [href*='sort=-wait']")).to be_present
      expect(doc.at_css("[data-test='approvals-board-title-cell'] [data-test='approvals-board-wait']")).to be_nil
      expect(doc.at_css("[data-test='approvals-board-wait']")).to be_present
    end

    it "keeps approve and decide in a cell pinned to the right edge" do
      review_ticket
      sign_in(owner)

      get member_home_approvals_path

      cell = doc.at_css("[data-test='approvals-board-actions']")
      expect(cell.ancestors("table").first["class"]).to include("ui-table--sticky-last")
      expect(cell.next_element).to be_nil
      expect(cell.at_css("[data-test='approvals-board-decide']")).to be_present
    end

    it "offers to tick the rows without a report from the group header" do
      review_ticket(title: "Bare one")
      review_ticket(title: "Bare two")
      reported = review_ticket(title: "Reported")
      create(:ticket_report, ticket: reported, organization: org, body: "Done.")
      sign_in(owner)

      get member_home_approvals_path

      button = doc.at_css("[data-test='approvals-select-no-report']")
      expect(button.text).to include(I18n.t("member.approvals.board.select_no_report", count: 2))
      expect(doc.css("input[data-no-report='true']").size).to eq(2)
    end

    it "keeps the count in the page header and the filter bar inside the panel" do
      review_ticket
      sign_in(owner)

      get member_home_approvals_path

      expect(doc.at_css("[data-test='approvals-header'] [data-test='approvals-counts']")).to be_present
      expect(doc.at_css("[data-test='approvals-board'] [data-test='approvals-counts']")).to be_nil
      expect(doc.at_css("[data-test='approvals-board-panel'] [data-test='approvals-filters']")).to be_present
    end
  end
end
