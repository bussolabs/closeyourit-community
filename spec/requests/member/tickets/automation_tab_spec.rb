# frozen_string_literal: true

require "rails_helper"

# CYRA-219 — la tab Automazione. Tutto ciò che mostra è già in tabella e non era reso da nessuna parte:
# result e review di OGNI tentativo, compresi quelli bocciati. Le domande, che prima erano in sola
# lettura, qui si rispondono.
RSpec.describe "Member ticket automation tab", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }
  let(:cto) { create(:account) }
  let(:host) { create(:agent_host, organization:, hostname: "minion-1.local") }

  before do
    create(:membership, :owner, organization:, account: cto)
    create(:project_membership, project:, account: cto)
    organization.update!(cto:)
    post login_path, params: { email: cto.email, password: "Secret123!" }
  end

  it "links only a declared event on the same analytics project" do
    Types::InstallDefaults.call(organization:)
    project.platforms << Types::Platform.find_by!(organization:, code: "web")
    project.update!(analytics_enabled: true)
    definition = project.analytics_event_definitions.create!(name: "checkout")
    workflow.update!(Agents::Workflows::ReleaseWatch.open_attributes(8.days.ago))
    create(:pageview, project:, name: "checkout", occurred_at: 4.days.ago)
    patch member_ticket_usage_event_path(ticket), params: { event_id: definition.id }
    expect(workflow.reload.usage_event_id).to eq(definition.id)
    get member_ticket_path(ticket, tab: "automation")
    expect(response.body).to include("usage-event-options")
    expect(Agents::Workflows::ReleaseOutcomes.new(ticket:, workflow:).call.first.signals).to include("tracked" => 1)
  end

  it "accepts one response from the reporter for the verified release only" do
    ticket.update!(reporter: cto)
    workflow.update!(Agents::Workflows::ReleaseWatch.open_attributes(1.day.ago))
    get member_ticket_path(ticket)
    release = Nokogiri::HTML(response.body).at_css("[data-test='release-response'] input[name=release]")["value"]
    path = member_ticket_release_response_path(ticket)
    post path, params: { release: "stale", answer: "resolved" }
    expect(response).to have_http_status(:not_found)
    post path, params: { release:, answer: "unresolved" }
    expect(response).to have_http_status(:see_other)
    post path, params: { release:, answer: "resolved" }
    expect(Ticketing::ReleaseResponse.where(ticket:).sole.answer).to eq("unresolved")
    windows = Agents::Workflows::ReleaseOutcomes.new(ticket:, workflow:, now: 8.days.from_now).call
    expect(windows.first.signals).to eq("reporter_unresolved" => 1)
  end

  it "renders completed and pending release windows together" do
    workflow.update!(Agents::Workflows::ReleaseWatch.open_attributes(8.days.ago))
    group = create(:error_group, project:, ticket:)
    create(:error_event, group:, occurred_at: 4.days.ago)
    get member_ticket_path(ticket, tab: "automation")
    panel = Nokogiri::HTML(response.body).at_css("[data-test='release-outcomes']")
    expect(panel.css("section").length).to eq(2)
    expect(panel.text).to include("7", "30")
    expect(panel.text).not_to include("translation missing")
  end

  it "reports priced and missing costs separately with CI time for the observed revision" do
    path = member_ticket_cost_input_path(ticket)
    patch path, params: { rates: { hourly: "-2" } }
    expect(response.status).to eq(422)
    patch path, params: { rates: { minutes: "15", hourly: "60", machine_hour: "12", ci_minute: "1" } }
    expect(response).to have_http_status(:see_other)
    sha = SecureRandom.hex(20)
    job = create(:github_ci_job, repository: create(:github_repository, project:))
    create(:github_ci_job_run, ci_job: job, head_sha: sha)
    create(:agent_attempt, workflow:, organization:, host:, phase: "autopilot", observed_head_sha: sha,
                           token_usage: { input_tokens: 100, cached_input_tokens: 50, output_tokens: 23 },
                           model: "model-a", cost_usd: 0.125, started_at: 5.minutes.ago, finished_at: 1.minute.ago, status: :approved)
    create(:agent_attempt, workflow:, organization:, host:, phase: "triage", model: "model-b",
                           started_at: 9.minutes.ago, finished_at: 6.minutes.ago, status: :approved)
    get member_ticket_path(ticket, tab: "automation")
    report = Nokogiri::HTML(response.body).at_css("[data-test='ticket-costs']")
    expect(report.at_css("[data-test='estimate']").text).to include("USD 18.525000")
    expect(report.text).to include("model-a", "model-b", "0.125000", "120", "0/1", "123 token")
  end

  it "keeps internal conversations private even when the customer can read the ticket" do
    customer = create(:account)
    create(:membership, organization:, account: customer, role: :customer)
    create(:project_membership, project:, account: customer)
    attempt = create(:agent_attempt, workflow:, organization:, host:, phase: "triage")
    Agents::AttemptConversation.create!(attempt:, messages: [ { role: "assistant", text: "Internal note" } ])
    delete logout_path
    post login_path, params: { email: customer.email, password: "Secret123!" }
    get member_ticket_path(ticket, tab: "automation", conversation: attempt.id)
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Internal note", "conversation-link", "ticket-costs")
  end

  it "opens only this ticket's conversation as plain text with an omission warning" do
    attempt = create(:agent_attempt, workflow:, organization:, host:, phase: "triage")
    row = Agents::AttemptConversation.create!(attempt:, messages: [ { role: "assistant", text: "<script>unsafe()</script>" } ], truncated: true)
    get member_ticket_path(ticket, tab: "automation")
    expect(response.body).not_to include("unsafe()")
    link = Nokogiri::HTML(response.body).at_css("[data-test='conversation-link']")
    get link["href"]
    expect(response.body).to include("&lt;script&gt;unsafe()&lt;/script&gt;", "conversation-truncated")
    expect(response.body).not_to include("<script>unsafe()")
    other = create(:ticket, organization:, project:, with_agent_workflow: true)
    get member_ticket_path(other, tab: "automation", conversation: row.attempt_id)
    expect(response.body).not_to include("unsafe()")
  end

  describe "release rule settings" do
    let!(:repository) { create(:github_repository, project:, release_probe: nil) }
    let!(:plan) do
      attempt = create(:agent_attempt, workflow:, organization:, host:, phase: "planner")
      Agents::Plan.create!(workflow:, attempt:, technical_analysis: "Plan", scenarios: [],
                          definition_of_done: [ "RSpec" ], notes: [], ticket_snapshot_digest: "snapshot")
    end

    before do
      workflow.update!(triage_requested_at: 3.hours.ago, triage_started_at: 3.hours.ago,
                       triaged_at: 2.hours.ago, planned_at: 1.hour.ago, approved_at: 30.minutes.ago,
                       frozen_plan: plan, plan_frozen_at: 30.minutes.ago)
    end

    def needs_row
      get member_ticket_path(ticket, tab: "automation")
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body).at_css("[data-test='automation-summary-needs']")
    end

    it "links the request to the project's GitHub settings" do
      row = needs_row
      expect(row.text).to include(I18n.t("member.tickets.automation.summary.needs.set_release_probe"))
      expect(row.at_css("a")["href"]).to eq(member_project_github_path(project))
      get row.at_css("a")["href"]
      expect(response).to have_http_status(:ok)
    end

    it "asks a GitHub manager when the reader lacks permission" do
      reader = create(:account)
      create(:membership, organization:, account: reader, role: :member)
      create(:project_membership, project:, account: reader)
      Authorization::SetAccountPermissions.call(organization:, account: reader, deny_keys: [ "github.manage" ], actor: cto)
      post login_path, params: { email: reader.email, password: "Secret123!" }
      row = needs_row
      expect(row.css("a")).to be_empty
      expect(row.text).to include(I18n.t("member.tickets.automation.summary.needs.ask_release_probe_manager"))
    end

    it "keeps questions ahead of settings" do
      create(:agent_clarification, workflow:, questions: [ "Which rule?" ])
      row = needs_row
      expect(row.css("a")).to be_empty
      expect(row.text).to include(I18n.t("member.tickets.automation.summary.needs.answer_questions", count: 1))
    end

    it "does not ask for settings when the approved plan has a release rule" do
      repository.update!(release_probe: :merge)
      plan.update!(candidate_items: [ { "repo" => repository.full_name, "base" => "main" } ],
                   completion_probe: { "kind" => "merge", "repo" => repository.full_name })
      row = needs_row
      expect(row.css("a")).to be_empty
      expect(row.text).to include(I18n.t("member.tickets.automation.summary.needs.nothing"))
    end
  end

  describe "i passi della lavorazione" do
    before do
      workflow.update!(triage_started_at: 3.minutes.ago, triaged_at: 2.minutes.ago)
      create(:agent_attempt, organization:, workflow:, host:, phase: "triage", status: :approved,
                             started_at: 3.minutes.ago, finished_at: 2.minutes.ago,
                             result: { "category" => "backend", "risk" => "low",
                                       "reasons" => [ "Tocca solo un service" ] },
                             review: { "status" => "accepted", "summary" => "Schema conforme." })
      create(:agent_attempt, organization:, workflow:, host:, phase: "planner", status: :review_failed,
                             started_at: 1.minute.ago, finished_at: 30.seconds.ago,
                             result: { "technical_analysis" => "Allineare il canale dei log" },
                             review: { "status" => "changes_requested", "summary" => "Mancano evidenze." })
    end

    it "mostra ogni tentativo con la macchina, le considerazioni e il verdetto della revisione" do
      get member_ticket_path(ticket, tab: "automation")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("minion-1.local")
      expect(response.body).to include("Tocca solo un service")
      expect(response.body).to include("Schema conforme.")
      # Il tentativo BOCCIATO è il punto: prima spariva, ed è quello che spiega perché non si avanza.
      expect(response.body).to include("Allineare il canale dei log")
      expect(response.body).to include("Mancano evidenze.")
    end

    it "opens each review with its outcome and reviewer, then the text across the full width" do
      Agents::Attempt.where(workflow:).update_all(reviewer_runtime: "claude")

      get member_ticket_path(ticket, tab: "automation")

      reviews = Nokogiri::HTML(response.body).css("[data-test='automation-step-review']")
      heads = reviews.map { |review| review.at_css("[data-test='automation-step-review-outcome']")&.text&.squish }
      outcome = ->(status) { "#{I18n.t("member.tickets.automation.steps.review_outcome.#{status}")} #{I18n.t("member.tickets.automation.steps.review_by", runtime: "claude")}" }
      expect(heads).to include(outcome.call(:accepted)).and include(outcome.call(:changes_requested))
      expect(reviews.map { |review| review["class"] }).to all(satisfy { |classes| !classes.include?("bg-") })
      expect(reviews.first.at_css("[data-test='automation-step-review-summary']")).to be_present
    end

    # CYRA-282 — un guasto tecnico riportato dalla macchina si legge sulla scheda del ticket, col motivo.
    it "mostra il motivo di un tentativo fallito" do
      create(:agent_attempt, organization:, workflow:, host:, phase: "autopilot", status: :failed,
                             started_at: 20.seconds.ago, finished_at: 10.seconds.ago,
                             failure_reason: "Processo terminato dal kernel OOM killer.",
                             result: {}, review: {})

      get member_ticket_path(ticket, tab: "automation")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(I18n.t("member.tickets.automation.steps.outcome.failed"))
      expect(response.body).to include("Processo terminato dal kernel OOM killer.")
    end

    # CYRA-802 — i rilievi del revisore erano l'unico pezzo della scheda senza una prova sua, e sono
    # quelli che dicono COSA correggere: il verdetto da solo dice soltanto che non si passa.
    it "mostra i rilievi della revisione, col dettaglio quando c'è" do
      create(:agent_attempt, organization:, workflow:, host:, phase: "autopilot", status: :review_failed,
                             started_at: 20.seconds.ago, finished_at: 10.seconds.ago, result: {},
                             review: { "status" => "changes_requested", "summary" => "Da rivedere.",
                                       "findings" => [
                                         { "severity" => "high", "aspect" => "test",
                                           "title" => "Manca la prova", "detail" => "Il ramo nuovo non è coperto" },
                                         { "severity" => "low", "aspect" => "stile", "title" => "Nome poco chiaro" }
                                       ] })

      get member_ticket_path(ticket, tab: "automation")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Manca la prova", "Il ramo nuovo non è coperto", "Nome poco chiaro")
    end

    it "shows the reviewer's verdict and one block per finding when the server turns the delivery down" do
      create(:agent_attempt, organization:, workflow:, host:, phase: "planner", status: :review_failed,
                             review_status: :unavailable, reviewer_runtime: "claude",
                             started_at: 20.seconds.ago, finished_at: 10.seconds.ago, result: {},
                             review: { "status" => "changes_requested", "summary" => "Da rivedere.",
                                       "findings" => [
                                         { "severity" => "major", "aspect" => "", "title" => "SC-5 not covered",
                                           "detail" => "No step builds it" },
                                         { "severity" => "info", "title" => "Name not given" }
                                       ] })

      get member_ticket_path(ticket, tab: "automation")

      page = Nokogiri::HTML(response.body)
      outcome = page.css("[data-test='automation-step-review-outcome']").map { |node| node.text.squish }
      expect(outcome.join).to include(I18n.t("member.tickets.automation.steps.review_outcome.changes_requested"))
      expect(outcome.join).not_to include(I18n.t("member.tickets.automation.steps.review_outcome.unavailable"))

      findings = page.at_css("[data-test='automation-review-findings']").css("[data-test='automation-review-finding']")
      expect(findings.map { |node| node.at_css("[data-test='automation-review-finding-severity']").text.squish })
        .to eq([ I18n.t("member.tickets.automation.steps.findings.severity.major"),
                 I18n.t("member.tickets.automation.steps.findings.severity.info") ])
      expect(findings.first.text).not_to include("·")
    end

    it "la tab dettaglio non porta con sé i passi (restano nella propria scheda)" do
      get member_ticket_path(ticket)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Mancano evidenze.")
    end

    # Un tentativo interrotto non ha consegnato: mostrargli i contatori a zero lo farebbe leggere come
    # "ha prodotto un piano vuoto" invece che "non è mai arrivato a produrne uno".
    it "un tentativo interrotto non mostra contatori a zero" do
      create(:agent_attempt, organization:, workflow:, host:, phase: "planner", status: :stale,
                             started_at: 20.seconds.ago, finished_at: 10.seconds.ago, result: {}, review: {})

      get member_ticket_path(ticket, tab: "automation")

      expect(response.body).to include(I18n.t("member.tickets.automation.steps.outcome.interrupted"))
      expect(response.body).not_to match(/definizione di fatto\s*<span[^>]*>0</)
    end

    # CYRA-1113 — il passo chiuso come abbandonato dice perché, invece di restare vuoto.
    it "un tentativo chiuso come abbandonato mostra il motivo della chiusura" do
      create(:agent_attempt, organization:, workflow:, host:, phase: "triage", status: :stale,
                             started_at: 20.minutes.ago, finished_at: 10.minutes.ago, result: {}, review: {},
                             failure_reason: "lease_released at=#{17.minutes.ago.utc.iso8601} minutes=3")

      get member_ticket_path(ticket, tab: "automation")

      text = Nokogiri::HTML(response.body).css("[data-test='automation-step-text']").map(&:text).join(" ")
      # La frase segue la lingua di chi legge: la si confronta con la traduzione, attorno all'ora.
      before_time, after_time = I18n.t("member.tickets.automation.steps.stale_reasons.lease_released",
                                       at: "|AT|", minutes: 3).split("|AT|")
      expect(text).to include(before_time, after_time)
    end

    # Dal passo alla scheda dell'host: senza il collegamento, per sapere com'è messa la macchina che ha
    # eseguito il tentativo (online, quanto lavora, come le va) bisogna ripescarla a mano nell'elenco.
    it "il nome della macchina porta alla sua scheda" do
      get member_ticket_path(ticket, tab: "automation")

      link = Nokogiri::HTML(response.body).at_css("[data-test='automation-step-host']")
      expect(link.name).to eq("a")
      expect(link[:href]).to eq(member_agent_path(host))
      expect(link.text).to eq("minion-1.local")
    end

    # `agents.view` è ORG-level, la tab la vede chi vede il PROGETTO: senza quel permesso il nome resta
    # testo, invece di offrire un link che porta a un accesso negato.
    it "chi non può vedere gli agenti legge il nome della macchina senza link" do
      member = create(:account)
      create(:membership, organization:, account: member, role: :member)
      create(:project_membership, project:, account: member)
      post login_path, params: { email: member.email, password: "Secret123!" }

      get member_ticket_path(ticket, tab: "automation")

      label = Nokogiri::HTML(response.body).at_css("[data-test='automation-step-host']")
      expect(label.name).to eq("span")
      expect(label.text).to eq("minion-1.local")
      expect(response.body).not_to include(member_agent_path(host))
    end
  end

  # CYRA-281 — su una lavorazione lunga i passi aperti sono decine di blocchi da scorrere prima di
  # arrivare al piano. Chiusi, la riga di intestazione basta a orientarsi; il testo resta lì per chi lo
  # cerca. Restano nel DOM anche da chiusi: è il browser a nasconderli, quindi la pagina si può ancora
  # cercare con Cmd+F e nessuna asserzione sui contenuti cambia.
  describe "i passi si aprono e si chiudono" do
    def steps(body) = Nokogiri::HTML(body).css("[data-test='automation-step']")

    before { workflow.update!(triage_started_at: 9.minutes.ago, triaged_at: 8.minutes.ago) }

    def attempt!(status, **overrides)
      create(:agent_attempt, organization:, workflow:, host:, status:,
             started_at: 5.minutes.ago, finished_at: 4.minutes.ago,
             result: { "technical_analysis" => "Allineare il canale dei log" },
             review: { "status" => "accepted", "summary" => "Schema conforme." }, **overrides)
    end

    it "un passo concluso è chiuso" do
      attempt!(:approved, phase: "planner")

      get member_ticket_path(ticket, tab: "automation")

      details = steps(response.body).first.at_css("details")
      expect(details).to be_present
      expect(details.attributes).not_to have_key("open")
      # Chiuso non vuol dire assente: il testo è nella pagina, solo ripiegato.
      expect(response.body).to include("Allineare il canale dei log")
    end

    it "il passo ancora in corso è aperto senza doverci cliccare" do
      attempt!(:running, phase: "planner", finished_at: nil)

      get member_ticket_path(ticket, tab: "automation")

      expect(steps(response.body).first.at_css("details").attributes).to have_key("open")
    end

    # Spiega perché il lavoro non avanza: è la prima cosa che si va a leggere, e chiuderla costringerebbe
    # a cercarla in fondo a una pila di tentativi riusciti.
    it "l'ultimo passo bocciato è aperto, i bocciati precedenti no" do
      attempt!(:review_failed, phase: "triage", started_at: 7.minutes.ago, finished_at: 6.minutes.ago)
      attempt!(:review_failed, phase: "planner", started_at: 3.minutes.ago, finished_at: 2.minutes.ago)

      get member_ticket_path(ticket, tab: "automation")

      primo, ultimo = steps(response.body).map { |step| step.at_css("details") }
      expect(primo.attributes).not_to have_key("open")
      expect(ultimo.attributes).to have_key("open")
    end

    # CYRA-384 — un tentativo interrotto non ha consegnato niente, ma il suo esito una spiegazione ce
    # l'ha: aprendolo si legge la differenza fra «interrotto» e «fallito», che decide se c'è qualcosa
    # da sistemare o solo da riprovare. Prima non apriva nulla e la sigla restava senza spiegazione.
    it "un passo senza niente da leggere apre almeno la spiegazione del suo esito" do
      attempt!(:stale, phase: "planner", result: {}, review: {})

      get member_ticket_path(ticket, tab: "automation")

      step = steps(response.body).first
      expect(step.text).to include(I18n.t("member.tickets.automation.steps.outcome.interrupted"))
      expect(step.at_css("[data-test='automation-step-outcome']")["title"])
        .to eq(I18n.t("member.tickets.automation.steps.outcome_hint.interrupted"))
    end
  end

  describe "una lavorazione ferma" do
    before do
      workflow.update!(triage_started_at: 3.minutes.ago, triaged_at: 2.minutes.ago,
                       blocked_at: Time.current, blocked_phase: "planner", blocked_kind: "attempt_limit",
                       blocked_reason: "review_limit: planner rejected 2 times")
      create(:agent_attempt, organization:, workflow:, host:, phase: "planner", status: :review_failed)
    end

    it "dice che è ferma e offre la via d'uscita" do
      get member_ticket_path(ticket, tab: "automation")

      expect(response.body).to include(I18n.t("member.tickets.automation.blocked.title"))
      expect(response.body).to include(member_ticket_automation_unblock_path(ticket))
    end

    # CYRA-598 — il banner è la prima cosa che si legge sulla scheda, e con un blocco dichiarato
    # dalla macchina la frase del tetto sarebbe falsa due volte: nomina la revisione, che non
    # c'entra, e mostra un conteggio che è ZERO, perché una consegna che dichiara un blocco è valida
    # e si chiude approved. Sarebbe uscito «La revisione ha respinto Pianificazione 0 volte di fila».
    it "quando a fermarla è stata la macchina il banner riporta il suo motivo, non la revisione" do
      workflow.update!(blocked_kind: "agent_blocked", blocked_phase: "triage",
                       blocked_reason: "agent_blocked: Il ticket è finito nella coda del prodotto sbagliato.")

      get member_ticket_path(ticket, tab: "automation")

      # La frase INTERA del banner, non solo il motivo: il motivo compare anche nella riga di sintesi
      # in testa alla scheda, quindi cercarlo e basta lascerebbe passare un banner rimasto com'era.
      atteso = I18n.t("member.tickets.automation.blocked.body_agent",
                      phase: I18n.t("member.tickets.automation.execution_phase.triage"),
                      reason: "Il ticket è finito nella coda del prodotto sbagliato.")
      expect(response.body).to include(CGI.escapeHTML(atteso))
      expect(response.body).not_to include("agent_blocked:")
      # E la frase del tetto non deve comparire da nessuna parte: nominerebbe la revisione e uno zero.
      falsa = I18n.t("member.tickets.automation.blocked.body",
                     phase: I18n.t("member.tickets.automation.execution_phase.triage"), count: 0)
      expect(response.body).not_to include(CGI.escapeHTML(falsa))
    end

    # CYRA-1098 — a stop from the server's own checks rejects no attempt, so the cap sentence said 0.
    { "candidate_check" => "body_candidate_check", "release_probe" => "body_release_probe" }.each do |kind, key|
      it "names the #{kind} stop instead of a zero rejection count" do
        workflow.update!(blocked_kind: kind, blocked_phase: "autopilot",
                         blocked_reason: "CI checks failed on the pull request")

        get member_ticket_path(ticket, tab: "automation")

        expected = I18n.t("member.tickets.automation.blocked.#{key}", reason: "CI checks failed on the pull request")
        expect(response.body).to include(CGI.escapeHTML(expected))
        zero = I18n.t("member.tickets.automation.blocked.body",
                      phase: I18n.t("member.tickets.automation.execution_phase.autopilot"), count: 0)
        expect(response.body).not_to include(CGI.escapeHTML(zero))
      end
    end

    # CYRA-1366 AC-1 — a cancelled trial release: the card says it in words, never the quoted code.
    it "names the trial release stop in words instead of its code" do
      workflow.update!(blocked_kind: "staging_deploy", blocked_phase: "closer_production",
                       blocked_reason: "staging_proof: staging_run_failed")

      get member_ticket_path(ticket, tab: "automation")

      expected = I18n.t("member.tickets.automation.blocked.body_staging_deploy.failed")
      expect(response.body).to include(CGI.escapeHTML(expected))
      expect(response.body).not_to include("staging_run_failed")
    end

    it "e la frase del tetto resta quella di prima quando a fermarla è stato il tetto" do
      get member_ticket_path(ticket, tab: "automation")

      atteso = I18n.t("member.tickets.automation.blocked.body",
                      phase: I18n.t("member.tickets.automation.execution_phase.planner"), count: 1)
      expect(response.body).to include(CGI.escapeHTML(atteso))
    end

    # CYRA-296: chi decide e chi gestisce il ticket sono la stessa persona in questo fixture (il CTO è
    # owner) — il form di annullamento del banner è l'UNICO, non se ne aggiunge un secondo fuori.
    it "mostra un solo form di annullamento quando la stessa persona decide e gestisce" do
      get member_ticket_path(ticket, tab: "automation")

      expect(response.body.scan(member_ticket_automation_cancellation_path(ticket)).size).to eq(1)
    end

    # Annullare è terminale e non azzera il blocco (resta come storia). Se il banner guardasse solo
    # blocked_at, una lavorazione chiusa continuerebbe a chiedere una decisione e a offrire "Riprova" —
    # che su un workflow annullato rifiuta sempre.
    it "su una lavorazione annullata sparisce: non c'è più niente da decidere" do
      workflow.update!(cancelled_at: Time.current, cancellation_reason: "Non serve più")

      get member_ticket_path(ticket, tab: "automation")

      expect(response.body).not_to include(I18n.t("member.tickets.automation.blocked.title"))
      expect(response.body).not_to include(member_ticket_automation_unblock_path(ticket))
    end

    # Chi vede il ticket ma non è né il CTO effettivo né chi lo gestisce trova comunque il riquadro (sa
    # perché la lavorazione sembra ferma) ma nessun pulsante: solo il nome di chi può decidere.
    it "chi non decide e non gestisce vede il riquadro ma non il pulsante" do
      other = create(:account)
      create(:membership, :admin, organization:, account: other)
      create(:project_membership, project:, account: other)
      post login_path, params: { email: other.email, password: "Secret123!" }

      get member_ticket_path(ticket, tab: "automation")

      expect(response.body).to include(I18n.t("member.tickets.automation.blocked.title"))
      expect(response.body).not_to include(member_ticket_automation_unblock_path(ticket))
      # Sul testo reso: il nome del CTO può contenere un apostrofo, che nell'HTML è `&#39;`.
      expect(Nokogiri::HTML(response.body).text).to include(I18n.t("member.tickets.automation.blocked.waiting_on_cto", name: cto.name))
    end
  end

  describe "una fase bocciata una sola volta, ancora riclamabile" do
    before do
      workflow.update!(triage_started_at: 3.minutes.ago, triaged_at: 2.minutes.ago)
      create(:agent_attempt, organization:, workflow:, host:, phase: "planner", status: :review_failed)
    end

    # CYRA-296: il tetto non è ancora esaurito (blocked_at è nil), quindi Unblock sarebbe un no-op — la
    # lavorazione riprova già da sola. Il riquadro spiega quale fase sta riprovando, senza offrire un
    # pulsante che non farebbe nulla.
    it "mostra il riquadro senza il pulsante Riprova, con la fase scritta in italiano" do
      get member_ticket_path(ticket, tab: "automation")

      expect(response.body).to include(I18n.t("member.tickets.automation.blocked.retrying_title"))
      expect(response.body).to include(I18n.t("member.tickets.automation.execution_phase.planner"))
      expect(response.body).not_to include(member_ticket_automation_unblock_path(ticket))
    end
  end

  describe "le domande di chiarimento" do
    let(:attempt) { create(:agent_attempt, organization:, workflow:, host:, phase: "triage") }
    let!(:clarification) do
      create(:agent_clarification, workflow:, attempt:,
                                    questions: [ "Chi deve vedere il risultato?", "Serve il backfill?" ])
    end

    before { workflow.update!(triage_started_at: 5.minutes.ago, triage_requested_at: nil) }

    # The open questions sit in the fixed side column with their answer field: no pointer line to
    # the Questions tab any more.
    it "drops the pointer to the Questions tab" do
      get member_ticket_path(ticket, tab: "automation")

      expect(response.body).not_to include(I18n.t("member.tickets.questions.from_automation"))
    end

    # Stesso fatto di sempre: dopo la cancellazione del commento di risposta, un commento qualsiasi
    # non deve riagganciare un chiarimento già chiuso e rimettere il ticket in coda.
    it "un commento qualsiasi non riapre un chiarimento già risposto" do
      comment = ticket.comments.create!(author: cto, body: "Una risposta")
      clarification.update!(response_comment: comment, response_snapshot: comment.body,
                            answered_at: Time.current)
      comment.destroy!
      workflow.update!(triage_requested_at: nil, triage_started_at: 5.minutes.ago)

      Ticketing::AddComment.call(ticket:, author: cto, params: { body: "Un commento normale" })

      expect(workflow.reload.triage_requested_at).to be_nil
      expect(clarification.reload.response_snapshot).to eq("Una risposta")
    end
  end

  # CYRA-410 — su un ticket appena creato la scheda si contraddiceva da sola: il badge diceva «In coda
  # per la valutazione» e due righe sotto si leggeva «La lavorazione non è mai partita», che suona come
  # un guasto invece che come un'attesa normale. E offriva di annullare qualcosa non ancora cominciato.
  describe "la lavorazione ancora in coda" do
    def queued_text(body) = Nokogiri::HTML(body).at_css("[data-test='automation-steps-queued']")&.text.to_s

    # CYRA-608 — la frase NON ripete più la parola dello stato: la dice già il badge due righe sopra,
    # e con le parole nuove ripeterla la contraddirebbe — «In lavorazione» accanto a «finché non parte
    # non c'è niente da leggere». Resta chiuso il difetto di CYRA-410: non si legge «non è mai
    # partita», che suona come un guasto invece che come un'attesa normale.
    it "descrive l'attesa senza ripetere la parola che il badge ha già detto" do
      get member_ticket_path(ticket, tab: "automation")

      expect(response).to have_http_status(:ok)
      pagina = Nokogiri::HTML(response.body)
      parola = I18n.t("member.tickets.automation.stage.to_plan")

      expect(pagina.at_css("[data-test='automation-summary']").text).to include(parola)
      expect(queued_text(response.body)).not_to include(parola)
      expect(queued_text(response.body)).to include(I18n.t("member.tickets.automation.steps.queued"))
      expect(pagina.text).not_to include(I18n.t("member.tickets.automation.steps.empty"))
    end

    it "dice da quando è in attesa e quanto ci vuole di solito" do
      workflow.update!(triage_requested_at: 3.minutes.ago)

      get member_ticket_path(ticket, tab: "automation")

      testo = queued_text(response.body)
      expect(testo).to include(I18n.l(workflow.reload.triage_requested_at, format: :short))
      expect(testo).to include(I18n.t("member.tickets.automation.steps.queued"))
    end

    # In secondo piano: sul rosso pieno del `danger_outline` l'annullamento pesava quanto l'attesa, su
    # una lavorazione che non ha ancora fatto niente.
    it "l'annullamento resta in secondo piano e dichiara cosa comporta" do
      get member_ticket_path(ticket, tab: "automation")

      pagina = Nokogiri::HTML(response.body)
      expect(pagina.at_css("[data-test='automation-cancel']")[:class]).not_to include("text-red-600")
      expect(pagina.at_css("[data-test='automation-cancel-effect']").text)
        .to include(I18n.t("member.tickets.automation.cancel_effect"))
    end

    # Una lavorazione che non è in coda per davvero (nessuna richiesta di valutazione) non deve
    # promettere un avvio che non arriverà: lì il testo neutro resta quello giusto.
    it "una lavorazione mai richiesta continua a dire che non è partita" do
      workflow.update!(triage_requested_at: nil)

      get member_ticket_path(ticket, tab: "automation")

      expect(Nokogiri::HTML(response.body).text).to include(I18n.t("member.tickets.automation.steps.empty"))
      expect(queued_text(response.body)).to be_empty
    end
  end

  describe "il gate sul piano" do
    let(:attempt) { create(:agent_attempt, organization:, workflow:) }

    before do
      workflow.update!(triaged_at: 2.minutes.ago, planned_at: Time.current, ticket_snapshot_digest: "snapshot")
      Agents::Plan.create!(workflow:, attempt:, technical_analysis: "Il piano", scenarios: [],
                           definition_of_done: [ "Spec verdi" ], notes: [], ticket_snapshot_digest: "snapshot")
    end

    it "mostra i pulsanti al CTO effettivo" do
      get member_ticket_path(ticket, tab: "automation")

      expect(response.body).to include("Il piano")
      expect(response.body).to include(member_ticket_automation_approval_path(ticket))
    end

    # Vedere la lavorazione è di chiunque veda il ticket; deciderne il piano no. Chi non è il CTO
    # effettivo legge tutto e non trova nessun pulsante — non un pulsante che poi rifiuta.
    it "li nasconde a chi non è il CTO effettivo" do
      other = create(:account)
      create(:membership, :admin, organization:, account: other)
      create(:project_membership, project:, account: other)
      post login_path, params: { email: other.email, password: "Secret123!" }

      get member_ticket_path(ticket, tab: "automation")

      expect(response.body).to include("Il piano")
      expect(response.body).not_to include(member_ticket_automation_approval_path(ticket))
    end
  end

  # CYRA-384 — la scheda apriva su decine di tentativi quasi identici e un testo lungo: chi doveva
  # decidere non trovava mai la riga che dice cosa è successo, perché il lavoro si è fermato e cosa
  # serve da lui. Le tre righe stanno in cima, prima di tutto il resto.
  describe "la sintesi in tre righe" do
    def pagina = Nokogiri::HTML(response.body)

    it "apre con cosa ha fatto, perché si è fermata e cosa serve" do
      workflow.update!(triage_started_at: 3.hours.ago, triaged_at: 2.hours.ago, planned_at: 1.hour.ago)
      create(:agent_attempt, organization:, workflow:, host:, phase: "planner", status: :approved,
                             started_at: 90.minutes.ago, finished_at: 1.hour.ago)

      get member_ticket_path(ticket, tab: "automation")

      sintesi = pagina.at_css("[data-test='automation-summary']")
      expect(sintesi).to be_present
      expect(sintesi.at_css("[data-test='automation-summary-done']").text)
        .to include(I18n.t("member.tickets.automation.execution_phase.planner"))
      expect(sintesi.at_css("[data-test='automation-summary-stopped']").text)
        .to include(I18n.t("member.tickets.automation.summary.stopped.awaiting_approval"))
      expect(sintesi.at_css("[data-test='automation-summary-needs']").text)
        .to include(I18n.t("member.tickets.automation.summary.needs.approve_plan"))
    end

    # La decisione sul piano si prende in cima, nella sintesi, non in fondo alla scheda del piano:
    # è l'azione che il ticket chiede di mettere in evidenza.
    it "porta in evidenza i pulsanti con cui si decide sul piano" do
      attempt = create(:agent_attempt, organization:, workflow:)
      workflow.update!(triaged_at: 2.minutes.ago, planned_at: Time.current, ticket_snapshot_digest: "snapshot")
      Agents::Plan.create!(workflow:, attempt:, technical_analysis: "Il piano", scenarios: [],
                           definition_of_done: [ "Spec verdi" ], notes: [], ticket_snapshot_digest: "snapshot")

      get member_ticket_path(ticket, tab: "automation")

      decisione = pagina.at_css("[data-test='automation-summary'] [data-test='automation-approve']")
      expect(decisione).to be_present
      # Un solo posto dove si decide: i pulsanti non restano anche in fondo al piano.
      expect(pagina.css("[data-test='automation-approve']").size).to eq(1)
    end

    it "una lavorazione mai partita non finge una sintesi" do
      workflow.update!(triage_requested_at: nil)

      get member_ticket_path(ticket, tab: "automation")

      expect(pagina.at_css("[data-test='automation-summary-done']").text)
        .to include(I18n.t("member.tickets.automation.summary.done.none"))
    end
  end

  # CYRA-384 — «19 tentativi interrotti fra 02:58 e 08:55»: in fila coprivano tutto il resto.
  describe "i tentativi ripetuti raccolti in una riga sola" do
    before do
      workflow.update!(triage_started_at: 5.hours.ago)
      # Fixture in blocco: la validazione tenant di ogni tentativo interroga la membership, e quattro
      # create di fila non sono l'N+1 di una richiesta di produzione.
      allow_n_plus_one do
        4.times do |index|
          create(:agent_attempt, organization:, workflow:, host:, phase: "triage", status: :stale,
                                 started_at: (300 - (index * 10)).minutes.ago,
                                 finished_at: (295 - (index * 10)).minutes.ago, result: {}, review: {})
        end
      end
    end

    it "li raccoglie in una riga che dice quanti sono e in quale arco di tempo" do
      get member_ticket_path(ticket, tab: "automation")

      gruppo = Nokogiri::HTML(response.body).at_css("[data-test='automation-step-group']")
      expect(gruppo).to be_present
      expect(gruppo.text).to include(I18n.t("member.tickets.automation.steps.count", count: 4))
      expect(gruppo.text).to include(I18n.t("member.tickets.automation.steps.outcome.interrupted"))
    end

    # Raccolti non vuol dire persi: il dettaglio resta nella pagina, dentro la riga che si apre.
    it "il dettaglio dei singoli tentativi resta apribile" do
      get member_ticket_path(ticket, tab: "automation")

      gruppo = Nokogiri::HTML(response.body).at_css("[data-test='automation-step-group']")
      expect(gruppo.css("[data-test='automation-step']").size).to eq(4)
      expect(gruppo.name).to eq("details")
      expect(gruppo[:open]).to be_nil
    end

    it "un tentativo con un esito diverso resta una riga per conto suo" do
      create(:agent_attempt, organization:, workflow:, host:, phase: "planner", status: :approved,
                             started_at: 10.minutes.ago, finished_at: 9.minutes.ago,
                             result: { "technical_analysis" => "Il piano scritto" })

      get member_ticket_path(ticket, tab: "automation")

      # CYRA-1003 — counted in the To plan tab: the Done tab repeats every attempt as the whole history.
      pagina = Nokogiri::HTML(response.body).at_css("[data-test='automation-anchor-to_plan']")
      fuori_dal_gruppo = pagina.css("[data-test='automation-step']").reject do |passo|
        passo.ancestors("[data-test='automation-step-group']").any?
      end
      expect(fuori_dal_gruppo.size).to eq(1)
    end
  end

  # CYRA-384 — «ogni sigla di stato è scritta in italiano e accompagnata da una frase che la spiega».
  describe "le sigle di stato spiegate" do
    it "explains the outcome on hover and lays the triage out as alert, facts and reasons" do
      workflow.update!(triage_started_at: 3.minutes.ago, triaged_at: 2.minutes.ago)
      create(:agent_attempt, organization:, workflow:, host:, phase: "triage", status: :approved,
                             started_at: 3.minutes.ago, finished_at: 2.minutes.ago,
                             result: { "state" => "needs-clarification", "category" => "backend", "risk" => "low",
                                       "capabilities" => %w[backend testing], "reasons" => [ "Tocca solo un service", "Manca la regola" ] },
                             review: { "status" => "accepted", "summary" => "Schema conforme." })

      get member_ticket_path(ticket, tab: "automation")

      page = Nokogiri::HTML(response.body)
      expect(page.at_css("[data-test='automation-glossary']")).to be_nil
      expect(page.at_css("[data-test='automation-step-outcome']")["title"]).to eq(I18n.t("member.tickets.automation.steps.outcome_hint.approved"))
      alert = page.at_css("[data-test='automation-triage-clarification']")
      expect(alert.text).to include(I18n.t("member.tickets.automation.steps.state_hint.needs_clarification"))
      expect(alert.at_css("a")["href"]).to eq(member_ticket_path(ticket, tab: "questions"))
      facts = page.at_css("[data-test='automation-triage-facts']").text
      expect(facts).to include("backend", I18n.t("member.tickets.automation.steps.risk.low"), "testing")
      # The attempt shows in its step tab and again in the Done history: read the first.
      expect(page.at_css("[data-test='automation-triage-reasons']").css("li").map(&:text)).to eq([ "Tocca solo un service", "Manca la regola" ])
    end
  end

  # The automator's open questions are answered from the Automation tab too; the Questions tab keeps them.
  describe "automator questions" do
    let!(:round) { create(:agent_clarification, workflow:, questions: [ "Which rounding?", "What about zero?" ]) }

    it "shows the open ones with an answer field in the fixed side column" do
      get member_ticket_path(ticket, tab: "automation")

      page = Nokogiri::HTML(response.body)
      round.questions.each do |question|
        expect(page.at_css("[data-test='ticket-side'] [data-test='automation-questions'] [data-test='ticket-answer-body-#{question.id}']")).to be_present
      end
    end

    # The step tabs switch the left column only; what holds for the whole workflow stays on the right.
    it "puts the step tabs on the left and the summary and the questions on the right" do
      get member_ticket_path(ticket, tab: "automation")

      page = Nokogiri::HTML(response.body)
      expect(page.at_css("[data-test='ticket-main'] [data-test='automation-step-tabs']")).to be_present
      expect(page.at_css("[data-test='ticket-side'] [data-test='automation-summary']")).to be_present
      expect(page.at_css("[data-test='ticket-main'] [data-test='automation-summary']")).to be_nil
      expect(page.at_css("[data-test='ticket-main'] [data-test='automation-questions']")).to be_nil
    end

    it "leaves out a question that already has an answer" do
      answered = round.questions.order(:position).first
      Ticketing::Questions::Reply.call(question: answered, author: cto, body: "Half up.")

      get member_ticket_path(ticket, tab: "automation")

      page = Nokogiri::HTML(response.body)
      expect(page.at_css("[data-test='ticket-question-#{answered.id}']")).to be_nil
    end

    it "shows «Ferma» on the summary and the attention dot on the tab while a question waits" do
      get member_ticket_path(ticket, tab: "automation")

      page = Nokogiri::HTML(response.body)
      expect(page.at_css("[data-test='automation-summary-badge']").text.strip)
        .to eq(I18n.t("member.tickets.automation.summary.halted_badge"))
      expect(page.at_css("[data-test='ticket-tab-automation-attention']")).to be_present
    end

    it "brings the person back to the Automation tab after answering from there" do
      question = round.questions.first

      post member_ticket_question_answers_path(ticket, question), params: { body: "Half up.", return_tab: "automation" }

      expect(response).to redirect_to(member_ticket_path(ticket, tab: "automation"))
    end
  end

  # CYRA-1114 — the current step tab said «Waiting for you» on every run, under a summary saying nothing
  # was needed. Tooltip and screen-reader text now follow the «what you need» row.
  describe "the current step tab" do
    def current_tab
      Nokogiri::HTML(response.body).at_css("[data-test='automation-step-tabs'] [data-test='approval-phase-current']")
    end

    def expect_current_label(text)
      tab = current_tab
      expect(tab["title"]).to eq(text)
      expect(tab.at_css(".sr-only").text.strip).to eq("— #{text}")
    end

    it "says «In progress» while the work carries on by itself, like the summary" do
      get member_ticket_path(ticket, tab: "automation")

      expect_current_label("In progress")
      expect(Nokogiri::HTML(response.body).at_css("[data-test='automation-summary-needs']").text)
        .to include(I18n.t("member.tickets.automation.summary.needs.nothing"))
      expect(current_tab["title"]).not_to eq(I18n.t("member.approvals.phase_state.current"))
    end

    it "says «Waiting for you» when the plan waits for the reader's decision" do
      workflow.update!(triage_started_at: 3.hours.ago, triaged_at: 2.hours.ago, planned_at: 1.hour.ago)

      get member_ticket_path(ticket, tab: "automation")

      expect_current_label(I18n.t("member.tickets.automation.current_step.waiting_for_you"))
      expect(current_tab["title"]).to eq("Waiting for you")
      expect(Nokogiri::HTML(response.body).at_css("[data-test='automation-summary-needs']").text)
        .to include(I18n.t("member.tickets.automation.summary.needs.approve_plan"))
    end

    it "says it waits for a decision when another person decides the plan" do
      project.update_column(:cto_id, create(:account, name: "Marta").id)
      workflow.update!(triage_started_at: 3.hours.ago, triaged_at: 2.hours.ago, planned_at: 1.hour.ago)

      get member_ticket_path(ticket, tab: "automation")

      expect_current_label("Waiting for a decision")
    end
  end

  describe "summary card" do
    it "lists who decides as the first row and drops the repeated sentence below" do
      get member_ticket_path(ticket, tab: "automation")

      page = Nokogiri::HTML(response.body)
      labels = page.css("[data-test='automation-summary'] dl dt").map { |dt| dt.text.strip }
      expect(labels).to eq([ I18n.t("member.tickets.automation.effective_cto"),
                             I18n.t("member.tickets.automation.summary.done.label"),
                             I18n.t("member.tickets.automation.summary.stopped.where_label"),
                             I18n.t("member.tickets.automation.summary.needs.label") ])
      expect(page.at_css("[data-test='automation-phase-hint']")).to be_nil
    end
  end
end
