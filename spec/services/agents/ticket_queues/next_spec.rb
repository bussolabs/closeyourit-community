# frozen_string_literal: true

require "rails_helper"

RSpec.describe Agents::TicketQueues::Next do
  subject(:result) { described_class.call(organization:, project_key:, host:) }

  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:, key: "CYAU") }
  let(:project_key) { project.key }
  let!(:repository) { create(:github_repository, project:) }
  # Host-first (CYAU-84): lo scope è la sola visibilità dell'host sul progetto (ProjectScope host-only, via il
  # service account dell'host). Nessun agente/comando nel percorso.
  let(:host) { host_seeing(project) }

  it "offers an automatically approved team ticket and stops offering it after a content change" do
    project.update!(supporter_enabled: true, auto_go_ahead_enabled: true)
    ticket = create(:ticket, :team_created, organization:, project:, with_agent_workflow: true,
                     title: "Sort the list", description: "Sort names alphabetically")
    expect(described_class.call(organization:, project_key:, host:).value).to be_nil

    Ticketing::SetAgentEligibility.call(ticket:, source: :automatic, eligibility: :allowed, reason: "Contained change",
                                        checksum: Ticketing::AgentEligibilityText.checksum(ticket:))
    Ticketing::AutoDecideAgentEligibility.call(ticket:)

    expect(described_class.call(organization:, project_key:, host:).value).to eq(ticket)

    Ticketing::AddComment.call(ticket:, author: ticket.reporter, params: { body: "Also reverse the date order" })

    expect(described_class.call(organization:, project_key:, host:).value).to be_nil
  end

  it "restituisce nil quando la coda non contiene ticket lavorabili" do
    expect(result).to be_ok
    expect(result.value).to be_nil
  end

  it "offers no work to a paused machine, like an empty queue" do
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    host.update!(paused_at: Time.current)

    expect(result).to be_ok
    expect(result.value).to be_nil
  end

  it "offers work again once the pause has expired" do
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    host.update!(paused_at: 2.hours.ago, paused_until: 1.minute.ago)

    expect(result.value).to eq(ticket)
  end

  it "rifiuta un host storico non Linux" do
    host.update_column(:platform, "darwin")

    expect(result).to be_err
    expect(result.error).to have_attributes(code: "R403-AGENT-006", status: :forbidden)
  end

  # Il candidato viene caricato `strict_loading`: un'associazione che il serializer legge ma il preload non
  # copre non degrada a query, SOLLEVA — e il preflight dell'host traduce l'eccezione in «snapshot coda
  # ticket non disponibile», cioè l'intera coda del progetto si ferma. È successo con `approved_by` del
  # piano: qui il candidato viene serializzato davvero, non solo caricato, così il preload resta legato a
  # ciò che il serializer tocca.
  it "serializza un candidato con piano approvato senza violare strict_loading" do
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    workflow = ticket.agent_workflow
    workflow.update!(ticket_snapshot_digest: "snapshot")
    attempt = create(:agent_attempt, organization:, workflow:)
    cto = create(:account, name: "Alessio")
    create(:membership, organization:, account: cto)
    Agents::Plan.create!(workflow:, attempt:, technical_analysis: "Piano", scenarios: [], definition_of_done: [],
                         notes: [], ticket_snapshot_digest: "snapshot", approved_by: cto, approved_at: Time.current)
    # CYRA-1362 — the plan travels as approved only while the work holds the approval.
    workflow.update!(approved_at: Time.current, approved_by: cto)

    candidate = result.value
    expect(candidate).to eq(ticket)
    payload = nil
    expect { payload = AgentTicketCandidateSerializer.new(candidate).as_json }
      .not_to raise_error
    expect(payload.dig("workflow", :current_plan)).to include(approved_by: "Alessio")
  end

  # Terza associazione, stessa storia: `review_candidate` porta all'host il commit approvato. Il
  # 2026-09-03 la coda CYRA e' morta con 500 per un'ora perche' il preload non la copriva, e il
  # difetto si sveglia solo quando una consegna e' gia' stata approvata — cioe' a lavoro avanzato.
  it "serializza un candidato con consegna approvata senza violare strict_loading" do
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    workflow = ticket.agent_workflow
    workflow.update!(ticket_snapshot_digest: "snapshot")
    repository = project.github_repository || create(:github_repository, project:, full_name: "bussolabs/app")
    candidato = create(:agent_delivery_candidate, :verified_passing, workflow:, organization:, repository:,
                                                  repository_full_name: repository.full_name, number: 7,
                                                  head_sha: "9" * 40, base_ref: "main")
    workflow.update!(review_candidate: candidato)

    payload = nil
    expect { payload = AgentTicketCandidateSerializer.new(result.value).as_json }.not_to raise_error
    expect(payload.dig("workflow", :frozen_candidate)).to include(head_sha: "9" * 40, number: 7)
  end

  it "può riproporre lo stesso candidato senza creare un claim" do
    candidate = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    expect do
      expect(result.value).to eq(candidate)
      expect(described_class.call(organization:, project_key:, host:).value).to eq(candidate)
    end.not_to change(Agents::Lease, :count)
  end

  it "sceglie la priorità più alta e poi il numero più basso" do
    low = create(:ticket, :agent_workable, organization:, project:,
                          priority: create(:ticket_priority, organization:, position: 0), with_agent_workflow: true)
    high_later = create(:ticket, :agent_workable, organization:, project:,
                                 priority: create(:ticket_priority, organization:, position: 10), with_agent_workflow: true)
    high_first = create(:ticket, :agent_workable, organization:, project:,
                                 priority: high_later.priority, with_agent_workflow: true)

    expect(result.value).to eq(high_later)
    expect(result.value).not_to eq(low)
    expect(result.value).not_to eq(high_first)
  end

  # CYRA-1354 — a parità di priorità passa prima il lavoro già avviato: un ticket da sviluppare, provare o
  # rilasciare viene prima di uno da smistare o pianificare. La priorità resta la prima regola.
  describe "lavoro avviato a parità di priorità" do
    let(:priority) { create(:ticket_priority, organization:, position: 5) }

    # Piano approvato e congelato, sviluppo consegnato e poi rimandato al lavoro dai controlli rossi.
    def in_correzione(ticket)
      workflow = ticket.agent_workflow
      workflow.update!(triaged_at: 3.hours.ago)
      attempt = create(:agent_attempt, workflow:, organization:, phase: "planner")
      plan = Agents::Plan.create!(workflow:, attempt:, technical_analysis: "Piano", scenarios: [],
                                  definition_of_done: [ "RSpec" ], notes: [], ticket_snapshot_digest: "snapshot",
                                  candidate_items: [ { "repo" => "bussolabs/x", "base" => "main" } ],
                                  completion_probe: { "kind" => "merge", "repo" => "bussolabs/x" })
      workflow.update!(planned_at: 2.hours.ago, approved_at: 2.hours.ago, frozen_plan: plan,
                       plan_frozen_at: 2.hours.ago, autopilot_started_at: 1.hour.ago,
                       autopilot_completed_at: 30.minutes.ago)
      workflow.send_phase_back_to_work!("autopilot")
      workflow.reload.update!(ci_fix_requested_at: Time.current)
      expect(workflow.ready_execution_phase).to eq("autopilot"), "il montaggio non descrive una correzione"
      ticket
    end

    def nuovo(priority: self.priority)
      create(:ticket, :agent_workable, organization:, project:, priority:, with_agent_workflow: true)
    end

    it "dà la correzione prima del ticket nuovo con numero più basso" do
      fresh = nuovo
      fix = in_correzione(nuovo)

      expect(fresh.number).to be < fix.number
      expect(result.value).to eq(fix)
    end

    # CYRA-1389 — started work goes first whatever the priority: with one machine, new tickets with a higher
    # priority kept it planning for hours while nothing reached staging.
    it "gives started work before a new ticket with a higher priority" do
      nuovo(priority: create(:ticket_priority, organization:, position: 10))
      fix = in_correzione(nuovo)

      expect(result.value).to eq(fix)
    end

    # CYRA-1474 — the triage takes about a minute and asks while the person who wrote is still on the page.
    it "gives the triage of a request just sent from the form before started work" do
      fix = in_correzione(nuovo)
      request = create(:ticket, :team_created, :agent_workable, organization:, project:, priority:, with_agent_workflow: true)

      expect(fix.number).to be < request.number
      expect(result.value).to eq(request)
    end

    it "leaves started work first once the request is no longer recent" do
      create(:ticket, :team_created, :agent_workable, organization:, project:, priority:, with_agent_workflow: true,
                                                      created_at: 61.minutes.ago)
      fix = in_correzione(nuovo)

      expect(result.value).to eq(fix)
    end

    it "fra due lavori avviati dà ancora il numero più basso" do
      nuovo
      first = in_correzione(nuovo)
      in_correzione(nuovo)

      expect(result.value).to eq(first)
    end

    it "conta come lavoro nuovo un piano riaperto, tornato alla pianificazione" do
      fresh = nuovo
      reopened = nuovo
      reopened.agent_workflow.update!(triaged_at: 1.hour.ago)
      expect(reopened.agent_workflow.ready_execution_phase).to eq("planner")

      expect(result.value).to eq(fresh)
    end
  end

  it "considera gli status open e in_progress ma esclude i done" do
    done_status = create(:ticket_status, :done, organization:)
    progress_status = create(:ticket_status, :in_progress, organization:)
    create(:ticket, :agent_workable, organization:, project:, status: done_status,
                    priority: create(:ticket_priority, organization:, position: 20), with_agent_workflow: true)
    candidate = create(:ticket, :agent_workable, organization:, project:, status: progress_status, with_agent_workflow: true)

    expect(result.value).to eq(candidate)
  end

  it "esclude un ticket con lease attivo e include quello con lease scaduto" do
    now = Time.zone.parse("2026-07-14 02:00:00")
    allow(Agents::Leases::Clock).to receive(:current).and_return(now)
    active = create(:ticket, :agent_workable, organization:, project:,
                             priority: create(:ticket_priority, organization:, position: 20), with_agent_workflow: true)
    expired = create(:ticket, :agent_workable, organization:, project:,
                              priority: create(:ticket_priority, organization:, position: 10), with_agent_workflow: true)
    create(:agent_lease, organization:, ticket: active,
                         host: create(:agent_host, organization:), expires_at: now + 1.second)
    create(:agent_lease, organization:, ticket: expired,
                         host: create(:agent_host, organization:), expires_at: now)

    expect(result.value).to eq(expired)
  end

  # CYRA-293 — la coda filtra sul lease, non sul titolare: un ticket preso in carico da una persona
  # sparisce dalla coda degli agenti senza che la query debba saperne nulla.
  it "esclude un ticket tenuto da una persona esattamente come uno tenuto da un host" do
    now = Time.zone.parse("2026-07-14 02:00:00")
    allow(Agents::Leases::Clock).to receive(:current).and_return(now)
    held_by_person = create(:ticket, :agent_workable, organization:, project:,
                                     priority: create(:ticket_priority, organization:, position: 20), with_agent_workflow: true)
    free = create(:ticket, :agent_workable, organization:, project:,
                           priority: create(:ticket_priority, organization:, position: 10), with_agent_workflow: true)
    create(:agent_lease, organization:, ticket: held_by_person, host: nil, agent: nil,
                         account: create(:membership, organization:).account, expires_at: now + 1.hour)

    expect(result.value).to eq(free)
  end

  it "salta la head deferita per il proprio host+fase e la lascia visibile a un altro host" do
    now = Time.zone.parse("2026-07-14 02:00:00")
    allow(Agents::Leases::Clock).to receive(:current).and_return(now)
    head = create(:ticket, :agent_workable, organization:, project:,
                           priority: create(:ticket_priority, organization:, position: 20), with_agent_workflow: true)
    second = create(:ticket, :agent_workable, organization:, project:,
                             priority: create(:ticket_priority, organization:, position: 10), with_agent_workflow: true)
    other_host = host_seeing(project)
    create(:agent_ticket_queue_deferral, organization:, host:, ticket: head,
                                         created_at: now - 1.minute, retry_at: now + 1.second)
    create(:agent_ticket_queue_deferral, organization:, host:, ticket: head,
                                         created_at: now - 2.minutes, retry_at: now - 1.second)

    expect(result.value).to eq(second)
    expect(described_class.call(organization:, project_key:, host: other_host).value).to eq(head)
  end

  it "ripropone il ticket quando il defer del proprio host+fase raggiunge retry_at" do
    now = Time.zone.parse("2026-07-14 02:00:00")
    allow(Agents::Leases::Clock).to receive(:current).and_return(now)
    candidate = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    create(:agent_ticket_queue_deferral, organization:, host:, ticket: candidate,
                                         created_at: now - 1.minute, retry_at: now)

    expect(result.value).to eq(candidate)
  end

  # Host-first (CYAU-79): l'host reclama la PROSSIMA FASE PRONTA del ticket, non una fase fissa.
  it "reclama un ticket pronto per una fase avanzata (host-scoped)" do
    planner_ready = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    planner_ready.agent_workflow.update!(triage_started_at: 2.minutes.ago, triaged_at: 1.minute.ago)

    expect(result.value).to eq(planner_ready)
  end

  it "reclama un ticket pronto per un closer avanzato" do
    now = Time.current
    candidate = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    candidate.agent_workflow.update!(
      triage_started_at: now, triaged_at: now, planned_at: now, approved_at: now, autopilot_started_at: now,
      autopilot_completed_at: now, autopilot_approved_at: now, closer_staging_started_at: now,
      # CYRA-504 — il via libera umano fa parte della catena: senza, la produzione non è reclamabile.
      closer_staging_completed_at: now, closer_staging_verified_at: 3.hours.ago, closer_production_approved_at: now
    )
    # CYRA-682 — una fase che tocca il repository non arriva in coda senza il vincolo congelato
    # all'approvazione: qui lo stato è montato a mano e va completato.
    congela_vincolo!(candidate.agent_workflow)

    expect(result.value).to eq(candidate) # fase pronta = closer_production
  end

  it "il defer di una fase non nasconde un ticket pronto per un'altra fase; sulla fase pronta sì" do
    now = Time.zone.parse("2026-07-14 02:00:00")
    allow(Agents::Leases::Clock).to receive(:current).and_return(now)
    planner_ready = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    planner_ready.agent_workflow.update!(triage_started_at: now - 2.minutes, triaged_at: now - 1.minute)
    # defer per la fase SBAGLIATA (triage) non correla con la fase pronta (planner) → resta visibile
    create(:agent_ticket_queue_deferral, organization:, host:, ticket: planner_ready,
                                         execution_phase: "triage", created_at: now - 1.minute, retry_at: now + 1.hour)

    expect(result.value).to eq(planner_ready)

    # defer sulla fase PRONTA (planner) correla per-riga → sparisce
    create(:agent_ticket_queue_deferral, organization:, host:, ticket: planner_ready,
                                         execution_phase: "planner", created_at: now, retry_at: now + 1.hour)

    expect(described_class.call(organization:, project_key:, host:).value).to be_nil
  end

  it "non attraversa il confine di progetto o tenant" do
    other_project = create(:project, organization:, key: "OTHR")
    foreign_project = create(:project, key: "CYAU")
    create(:ticket, :agent_workable, organization:, project: other_project,
                    priority: create(:ticket_priority, organization:, position: 20), with_agent_workflow: true)
    create(:ticket, :agent_workable, organization: foreign_project.organization, project: foreign_project,
                    priority: create(:ticket_priority, organization: foreign_project.organization, position: 30), with_agent_workflow: true)
    candidate = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    expect(result.value).to eq(candidate)
  end

  # Host-first (CYAU-84): il capability gate agent-based è spostato host-side → la certificazione dell'host.
  it "rifiuta un host non certificato (gate host-side)" do
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    host.update!(certified_at: nil)

    expect(result).to be_err
    expect(result.error).to have_attributes(code: "R403-AGENT-006", status: :forbidden)
  end

  it "rifiuta un progetto fuori dallo scope dell'host senza rivelarne l’esistenza" do
    other_project = create(:project, organization:, key: "OTHR")
    create(:github_repository, project: other_project, installation: repository.installation)

    result = described_class.call(organization:, project_key: other_project.key, host:)

    expect(result).to be_err
    expect(result.error).to have_attributes(code: "R404-AGENT-002", status: :not_found)
  end

  it "accetta un progetto reso visibile all'host attraverso un gruppo" do
    group = create(:group, organization:)
    project.update!(group:)
    group_host = host_seeing_group(group)
    candidate = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

    expect(described_class.call(organization:, project_key:, host: group_host).value).to eq(candidate)
  end

  it "rifiuta un progetto di un altro tenant" do
    foreign_project = create(:project, key: "OTHR")
    create(:github_repository, project: foreign_project)

    result = described_class.call(organization:, project_key: foreign_project.key, host:)

    expect(result).to be_err
    expect(result.error).to have_attributes(code: "R404-AGENT-002", status: :not_found)
  end

  it "rifiuta un progetto senza repository attestabile" do
    repository.destroy!

    expect(result).to be_err
    expect(result.error).to have_attributes(code: "R404-AGENT-002", status: :not_found)
  end

  it "non rivela il progetto se il service account dell'host non lo vede" do
    create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    blind_host = host_seeing_nothing

    result = described_class.call(organization:, project_key:, host: blind_host)

    expect(result).to be_err
    expect(result.error).to have_attributes(code: "R404-AGENT-002", status: :not_found)
  end

  describe "gate di eleggibilità agenti (CYRA-184)" do
    it "esclude i ticket ancora da valutare" do
      create(:ticket, organization:, project:, with_agent_workflow: true)

      expect(result.value).to be_nil
    end

    it "esclude i ticket bloccati" do
      create(:ticket, :agent_blocked, organization:, project:, with_agent_workflow: true)

      expect(result.value).to be_nil
    end

    # Il gate precede l'ordinamento: un ticket vietato non viene "scelto e poi scartato", non entra
    # proprio nell'insieme dei candidati, nemmeno a priorità massima.
    it "salta un ticket bloccato a priorità più alta e serve quello consentito" do
      create(:ticket, :agent_blocked, organization:, project:,
                      priority: create(:ticket_priority, organization:, position: 90), with_agent_workflow: true)
      workable = create(:ticket, :agent_workable, organization:, project:,
                                 priority: create(:ticket_priority, organization:, position: 1), with_agent_workflow: true)

      expect(result.value).to eq(workable)
    end

    it "torna a servire un ticket appena viene consentito" do
      ticket = create(:ticket, organization:, project:, with_agent_workflow: true)
      expect(result.value).to be_nil

      ticket.update!(agent_eligibility: :allowed)

      expect(described_class.call(organization:, project_key:, host:).value).to eq(ticket)
    end

    # CYRA-770 — è la prova che regge tutto il ticket: il parere dell'AI non apre nessuna coda.
    # Prima il verdetto del modello finiva nella stessa colonna che questa query interroga, quindi
    # bastava che l'AI dicesse «lavorabile» perché un agente prendesse il ticket senza che nessuna
    # persona lo avesse consentito.
    describe "il parere dell'AI non vale come consenso (CYRA-770)" do
      it "esclude un ticket con parere favorevole ma nessuna decisione" do
        create(:ticket, :agent_advice_allowed, organization:, project:, with_agent_workflow: true)

        expect(result.value).to be_nil
      end

      it "lo serve solo dopo che una persona lo ha consentito" do
        ticket = create(:ticket, :agent_advice_allowed, organization:, project:, with_agent_workflow: true)
        expect(result.value).to be_nil

        Ticketing::SetAgentEligibility.call(ticket:, source: :human, eligibility: "allowed",
                                            reason: "Lo seguo io.", actor: ticket.reporter)

        expect(described_class.call(organization:, project_key:, host:).value).to eq(ticket)
      end
    end

    # REGRESSIONE: il gate vive nella query di Next, NON dentro READY_EXECUTION_PHASE_SQL. Se qualcuno
    # lo spostasse nel CASE, un ticket bloccato risulterebbe "senza fase pronta" — una bugia che
    # farebbe divergere il gemello Ruby dal SQL e romperebbe Selection.issue.
    it "non altera la fase pronta calcolata dal workflow del ticket bloccato" do
      blocked = create(:ticket, :agent_blocked, organization:, project:, with_agent_workflow: true)

      expect(blocked.agent_workflow.ready_execution_phase).to eq("triage")
      expect(Agents::Workflow.where(id: blocked.agent_workflow.id)
                             .pick(Arel.sql(Agents::Workflow::READY_EXECUTION_PHASE_SQL))).to eq("triage")
    end
  end

  # Host che vede il progetto tramite il proprio service account (ProjectScope host-only). Handle
  # auto-dedotto e deduplicato da Accounts::Service::Create, quindi ogni host ottiene un handle unico.
  def host_seeing(project)
    service_account = Accounts::Service::Create.call(organization:, name: "Host SA", project_ids: [ project.id ]).value
    create(:agent_host, organization:, service_account:)
  end

  def host_seeing_group(group)
    service_account = Accounts::Service::Create.call(organization:, name: "Host SA", group_ids: [ group.id ]).value
    create(:agent_host, organization:, service_account:)
  end

  def host_seeing_nothing
    service_account = Accounts::Service::Create.call(organization:, name: "Host SA").value
    create(:agent_host, organization:, service_account:)
  end
end
