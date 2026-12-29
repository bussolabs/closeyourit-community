# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ticketing::RejectReview do
  let(:org) { create(:organization) }
  let(:project) { create(:project, organization: org) }
  let(:in_review) { create(:ticket_status, :in_review, organization: org, position: 2) }
  let!(:in_progress) { create(:ticket_status, :in_progress, organization: org, position: 1) }
  let(:ticket) { create(:ticket, organization: org, project: project, status: in_review, with_agent_workflow: true) }
  let(:actor) { ticket.reporter }
  let(:reason) { "Manca il test sul caso limite" }

  def reject(**overrides)
    described_class.call(
      **{ organization: org, ticket: ticket, reason: reason, actor: actor }.merge(overrides)
    )
  end

  it "riporta il ticket sul primo status in_progress non review-gate (Result.ok)" do
    result = reject
    expect(result).to be_ok
    expect(ticket.reload.status).to eq(in_progress)
  end

  it "sceglie il target per position tra più candidati in_progress" do
    ahead = create(:ticket_status, :in_progress, organization: org, position: 0, label: "Doing")
    reject
    expect(ticket.reload.status).to eq(ahead)
  end

  it "ignora i candidati inattivi" do
    in_progress.update!(active: false)
    fallback = create(:ticket_status, :in_progress, organization: org, position: 5, label: "WIP")
    reject
    expect(ticket.reload.status).to eq(fallback)
  end

  it "registra un evento review_rejected con label prima→dopo e reason snapshottata" do
    expect { reject }.to change(Ticketing::Event, :count).by(1)

    event = Ticketing::Event.last
    expect(event.action).to eq("review_rejected")
    expect(event.actor).to eq(actor)
    # `mode` è nell'audit di proposito: "rifiutato" e "rifiutato rimandandolo all'agente" sono due
    # decisioni diverse, e a distanza di mesi la differenza non si ricostruisce da nient'altro.
    expect(event.data).to eq(
      "status" => { "from" => in_review.label, "to" => in_progress.label },
      "reason" => reason,
      "mode" => "hold"
    )
  end

  it "registra true_actor in impersonation" do
    god = create(:account)
    reject(true_actor: god)
    expect(Ticketing::Event.last.true_actor).to eq(god)
  end

  it "crea il commento col motivo a firma dell'attore" do
    expect { reject }.to change(Ticketing::Comment, :count).by(1)

    comment = Ticketing::Comment.last
    expect(comment.body).to eq(reason)
    expect(comment.author).to eq(actor)
    expect(comment.ticket).to eq(ticket)
  end

  it "accoda NotifyJob con l'evento e CommentNotifyJob per il commento" do
    expect { reject }.to have_enqueued_job(Ticketing::NotifyJob)
      .and have_enqueued_job(Ticketing::CommentNotifyJob)
  end

  # Il rifiuto umano su una lavorazione automatica ha due significati diversi, e prima ne aveva zero:
  # cambiava lo stato del ticket e non toccava il workflow, quindi la fase restava conclusa e non
  # approvata — né riproposta dalla coda né segnalata come ferma. Il ticket spariva, e l'unico modo di
  # farlo ripartire era uno sblocco a mano.
  describe "lavorazione automatica: i due modi di rifiutare" do
    let(:workflow) { ticket.agent_workflow }

    before do
      now = Time.current
      workflow.update!(triage_started_at: now, triaged_at: now, planned_at: now, approved_at: now,
                       autopilot_started_at: now, autopilot_completed_at: now)
    end

    %i[hold rework].each do |mode|
      it "records the verified delivery before #{mode}" do
        candidate = create(:agent_delivery_candidate, :verified_passing, workflow:, organization: org)
        workflow.update!(review_candidate: candidate, candidate_verified_at: candidate.verified_at)
        expect(reject(mode:)).to be_ok
        event = Ticketing::Event.find_by!(ticket:, action: "review_rejected")
        expect(event.data["delivery"]).to eq("candidate_id" => candidate.id, "head_sha" => candidate.head_sha,
                                             "attempt_id" => candidate.attempt_id)
      end
    end

    it "rejects a stale ticket that was closed before locking" do
      ticket.status
      Ticketing::Ticket.find(ticket.id).update!(status: create(:ticket_status, :done, organization: org))
      expect(reject.error.code).to eq("R409-WORKFLOW-013")
      expect(ticket.events.where(action: "review_rejected")).to be_empty
    end

    it "rejects a stale ticket that left review before locking" do
      ticket.status
      Ticketing::Ticket.find(ticket.id).update!(status: in_progress)
      expect(reject.error.code).to eq("R422-TICKET-006")
      expect(ticket.events.where(action: "review_rejected")).to be_empty
    end

    it "leaves a delivery replaced before locking untouched" do
      candidate = create(:agent_delivery_candidate, :verified_passing, workflow:, organization: org)
      Agents::Workflow.find(workflow.id).update!(review_candidate: candidate, candidate_verified_at: candidate.verified_at)
      expect(reject(mode: :rework).error.code).to eq("R409-WORKFLOW-021")
      expect(workflow.reload.review_candidate).to eq(candidate)
      expect(ticket.events.where(action: "review_rejected")).to be_empty
    end

    it "keeps the original hold after a status-only return to review" do
      candidate = create(:agent_delivery_candidate, :verified_passing, workflow:, organization: org)
      workflow.update!(review_candidate: candidate, candidate_verified_at: candidate.verified_at)
      expect(reject(mode: :hold)).to be_ok
      ticket.update!(status: in_review)
      expect(reject(mode: :rework).error.code).to eq("R409-WORKFLOW-021")
      expect(ticket.events.where(action: "review_rejected").sole.data["mode"]).to eq("hold")
      expect(workflow.reload.review_candidate).to eq(candidate)
    end

    it "keeps notes unsent when the phase did not restart" do
      note = create(:ticket_review_note, ticket:)
      expect(workflow).to receive(:send_phase_back_to_work!).with("autopilot").and_return(false)
      expect(reject(mode: :rework)).to be_ok
      expect(note.reload).not_to be_sent
    end

    it "rework: la fase torna in coda" do
      expect(workflow.ready_execution_phase).to be_nil

      expect(reject(mode: :rework)).to be_ok

      workflow.reload
      expect(workflow.autopilot_started_at).to be_nil
      expect(workflow.autopilot_completed_at).to be_nil
      expect(workflow.ready_execution_phase).to eq("autopilot")
    end

    it "rework: il budget di revisione riparte, così i tentativi dichiarati sono davvero due" do
      workflow.update!(blocked_at: Time.current, blocked_phase: "autopilot", blocked_kind: "attempt_limit", blocked_reason: "review_limit")

      expect(reject(mode: :rework)).to be_ok

      workflow.reload
      expect(workflow.blocked_at).to be_nil
      expect(workflow.blocked_phase).to be_nil
      expect(workflow.review_budget_from).to be_present
    end

    it "hold: il ticket torna in lavorazione ma nessuno lo ripropone alle macchine" do
      expect(reject(mode: :hold)).to be_ok

      workflow.reload
      expect(workflow.autopilot_completed_at).to be_present
      expect(workflow.ready_execution_phase).to be_nil
    end

    # Il default protegge i canali che non conoscono ancora la scelta (CLI, integrazioni): mai una
    # ripartenza che nessuno ha chiesto.
    it "senza mode si comporta come hold" do
      expect(reject).to be_ok
      expect(workflow.reload.ready_execution_phase).to be_nil
    end

    it "un mode sconosciuto non fa ripartire niente" do
      expect(reject(mode: "riprova-tutto")).to be_ok
      expect(workflow.reload.ready_execution_phase).to be_nil
    end

    it "non tocca un workflow annullato o completato" do
      workflow.update!(cancelled_at: Time.current)

      expect(reject(mode: :rework)).to be_ok
      expect(workflow.reload.autopilot_completed_at).to be_present
    end

    # CYRA-1135 — the notes on delivered lines leave with the rejection for rework, in its own transaction.
    describe "note sulle righe" do
      let!(:notes) { [ create(:ticket_review_note, ticket:), create(:ticket_review_note, ticket:, start_line: 4, end_line: 6) ] }

      it "rework: le note da inviare diventano inviate, legate all'evento del rifiuto" do
        expect(reject(mode: :rework)).to be_ok

        event = Ticketing::Event.where(ticket:, action: "review_rejected").last
        expect(notes.map(&:reload)).to all(be_sent)
        expect(notes.map(&:sent_event_id)).to all(eq(event.id))
      end

      it "rework: una nota già inviata resta legata al rifiuto che l'ha portata" do
        old_event = create(:ticket_event, ticket:)
        notes.first.update_columns(sent_at: 1.day.ago, sent_event_id: old_event.id)

        reject(mode: :rework)

        expect(notes.first.reload.sent_event_id).to eq(old_event.id)
        expect(notes.last.reload.sent_event_id).not_to eq(old_event.id)
      end

      # AC-10
      it "hold: nessuna macchina riparte e le note restano da inviare" do
        expect { expect(reject(mode: :hold)).to be_ok }.not_to change(Agents::Attempt, :count)

        expect(workflow.reload.ready_execution_phase).to be_nil
        expect(notes.map(&:reload)).to all(have_attributes(sent_at: nil, sent_event_id: nil))
      end

      it "rework su un workflow annullato: nessuno le riceverebbe, restano da inviare" do
        workflow.update!(cancelled_at: Time.current)

        reject(mode: :rework)

        expect(notes.map(&:reload)).not_to include(be_sent)
      end

      it "stessa transazione: se l'evento fallisce, le note restano da inviare" do
        allow(Ticketing::RecordActivity).to receive(:call).and_raise(ActiveRecord::RecordInvalid)

        expect { reject(mode: :rework) }.to raise_error(ActiveRecord::RecordInvalid)

        expect(notes.map(&:reload)).not_to include(be_sent)
        expect(workflow.reload.ready_execution_phase).to be_nil
      end

      it "il motivo scritto resta obbligatorio anche con le note" do
        result = reject(mode: :rework, reason: " ")

        expect(result.error.code).to eq("R422-TICKET-007")
        expect(notes.map(&:reload)).not_to include(be_sent)
      end
    end
  end

  # CYRA-1377 — dopo il sì, rimandare indietro solo l'ultima fase lasciava il sì scritto: rifatto, il lavoro
  # andava dritto al rilascio, e dopo la prova in staging ripartiva la prova senza che nessuno riapprovasse.
  describe "lavoro già approvato, respinto da rifare" do
    let(:workflow) { ticket.agent_workflow }
    let!(:repository) { create(:github_repository, project:) }

    before { versioni_uscite("v0.88.0", "v0.89.0-beta.1") }

    # Approvato, la prova in staging non ancora partita.
    def approvato!
      pronta_per!(workflow, "closer_staging")
    end

    # Provato in staging e fermo ad aspettare il via libera alla produzione (RequestProductionApproval).
    def in_attesa_del_via_libera!
      approvato!
      now = Time.current
      workflow.update!(closer_staging_started_at: now, closer_staging_completed_at: now,
                       closer_staging_by_host_id: create(:agent_host, organization: org).id,
                       closer_staging_checks_count: 2, closer_staging_next_check_at: now + 5.minutes)
      commit_verificato!(workflow)
      assigned_version(workflow, "closer_staging", version: "v0.89.0-beta.1")
      Agents::Workflows::Block.call(workflow:, phase: Agents::Workflows::RequestProductionApproval::PHASE,
                                    kind: Agents::Workflows::RequestProductionApproval::KIND,
                                    reason: Agents::Workflows::RequestProductionApproval::KIND)
      workflow.reload
    end

    def senza_traccia_del_rilascio
      have_attributes(
        autopilot_approved_at: nil, autopilot_approved_by_id: nil, autopilot_started_at: nil,
        autopilot_completed_at: nil, candidate_verified_at: nil, review_candidate_id: nil,
        closer_staging_started_at: nil, closer_staging_completed_at: nil, closer_staging_by_host_id: nil,
        closer_staging_verified_at: nil, closer_staging_next_check_at: nil, closer_staging_checks_count: 0,
        closer_production_approved_at: nil, closer_production_started_at: nil,
        closer_production_completed_at: nil, blocked_at: nil, blocked_kind: nil
      )
    end

    # AC-1
    it "prima dello staging: il sì sparisce e il lavoro torna alla scrittura del codice" do
      approvato!

      expect(reject(mode: :rework)).to be_ok

      expect(workflow.reload).to senza_traccia_del_rilascio
      expect(workflow.approved_at).to be_present
      expect(workflow.ready_execution_phase).to eq("autopilot")
      expect(ticket.reload.status).to eq(in_progress)
      expect(Ticketing::Event.last.data).to include("mode" => "rework", "approval_withdrawn" => true)
    end

    it "prima dello staging, senza numero di prova, non chiede niente a GitHub" do
      approvato!
      expect(Github::Client).not_to receive(:new)

      expect(reject(mode: :rework)).to be_ok
    end

    # AC-2, R-2
    it "dopo la prova in staging: riparte dal codice, senza prova, via libera né numero per la produzione" do
      in_attesa_del_via_libera!
      assigned_version(workflow, "closer_production", version: "v0.89.0", sha: "a" * 40)
      verified_at = workflow.closer_staging_verified_at

      expect(reject(mode: :rework)).to be_ok

      expect(workflow.reload).to senza_traccia_del_rilascio
      expect(workflow.ready_execution_phase).to eq("autopilot")
      expect(Agents::ReleaseAssignment.find_by(workflow:, execution_phase: "closer_production")).to be_nil
      # Il numero di prova già pubblicato avanza; il definitivo resta, perché il codice è già sulla linea
      # principale con la sua intestazione delle novità (R-1).
      expect(Agents::ReleaseAssignment.find_by(workflow:, execution_phase: "closer_staging"))
        .to have_attributes(version: "v0.89.0-beta.2", landed_at: be_within(1.second).of(verified_at))
    end

    it "dopo la prova in staging: chiude la prova del rilascio ancora aperta" do
      in_attesa_del_via_libera!
      probe = workflow.probes.create!(kind: "deploy_smoke", bound_at: 5.minutes.ago, next_check_at: 1.minute.ago,
                                      expected: { "version" => "v0.89.0-beta.1", "sha" => "a" * 40 })

      reject(mode: :rework)

      expect(probe.reload.closed_at).to be_present
      expect(probe.evidence).to include("closed_by" => "human", "reason" => "rejected_for_rework")
    end

    # AC-3 — the new delivery, verified like any other, stops before a person and nowhere else.
    it "la nuova consegna aspetta l'approvazione di una persona prima di qualunque rilascio" do
      in_attesa_del_via_libera!
      reject(mode: :rework)

      now = Time.current
      workflow.reload.update!(autopilot_started_at: now, autopilot_completed_at: now, candidate_verified_at: now)

      expect(workflow.ready_execution_phase).to be_nil
      expect(workflow.phase).to eq("awaiting_autopilot_approval")
      expect(Agents::Workflows::PhaseResolver.waiting_on_you?(workflow.phase)).to be(true)
      expect(Agents::Workflow.where(id: workflow.id)
                             .pick(Arel.sql(Agents::Workflow::READY_EXECUTION_PHASE_SQL))).to be_nil

      # Only a person's yes moves it on, and only to the staging run.
      expect(Agents::Workflows::ApproveAutopilot.call(workflow:, actor:)).to be_ok
      expect(workflow.reload.ready_execution_phase).to eq("closer_staging")
    end

    # R-2, CYRA-1367 — a stable tag already published never moves: the new release takes the next free patch,
    # and no heading on the main line names that number yet.
    it "con la versione definitiva già pubblicata, il nuovo rilascio prende il numero libero dopo" do
      in_attesa_del_via_libera!
      versioni_uscite("v0.88.0", "v0.89.0-beta.1", "v0.89.0")

      expect(reject(mode: :rework)).to be_ok

      expect(Agents::ReleaseAssignment.find_by(workflow:, execution_phase: "closer_staging"))
        .to have_attributes(version: "v0.89.1-beta.1", landed_at: nil)
    end

    # The checks are made again under the locks: a release claimed after the first look wins, and nothing changes.
    it "un rilascio preso in carico fra il primo controllo e il lock: non cambia niente" do
      in_attesa_del_via_libera!
      allow(workflow).to receive(:lock!).and_wrap_original do |original, *args|
        create(:agent_attempt, workflow:, phase: "closer_staging", status: :running)
        original.call(*args)
      end

      result = reject(mode: :rework)

      expect(result.error.code).to eq("R409-WORKFLOW-021")
      expect(ticket.reload.status).to eq(in_review)
      expect(workflow.reload).to have_attributes(autopilot_approved_at: be_present,
                                                 closer_staging_verified_at: be_present)
      expect(Agents::ReleaseAssignment.find_by(workflow:, execution_phase: "closer_staging").version)
        .to eq("v0.89.0-beta.1")
    end

    # Two people (or two clicks) rejecting at once: the second finds the ticket already out of review.
    it "un secondo rifiuto arrivato insieme al primo non rifà niente" do
      in_attesa_del_via_libera!
      allow(ticket).to receive(:lock!).and_wrap_original do |original, *args|
        Ticketing::Ticket.where(id: ticket.id).update_all(status_id: in_progress.id)
        original.call(*args)
      end

      expect { @result = reject(mode: :rework) }.not_to change(Ticketing::Event, :count)

      expect(@result.error.code).to eq("R422-TICKET-006")
      expect(workflow.reload).to have_attributes(autopilot_approved_at: be_present,
                                                 closer_staging_verified_at: be_present)
    end

    # CYRA-1473 — approved work stopped before its staging delivery is out of review: it can still go back.
    describe "stopped before the staging delivery, with the ticket out of review" do
      before do
        approvato!
        workflow.update!(closer_staging_started_at: Time.current)
        ticket.update!(status: in_progress)
      end

      def stop!(phase: "closer_staging", kind: "agent_blocked")
        Agents::Workflows::Block.call(workflow:, phase:, kind:, reason: "the proposal moved after the approval")
      end

      it "goes back to the machine and waits for a new approval" do
        stop!

        expect(reject(mode: :rework)).to be_ok

        expect(workflow.reload).to senza_traccia_del_rilascio
        expect(workflow.ready_execution_phase).to eq("autopilot")
        expect(ticket.reload.status).to eq(in_progress)
        expect(Ticketing::Event.last.data).to include("mode" => "rework", "approval_withdrawn" => true)
      end

      it "stays out of reach while the release is not stopped" do
        expect(reject(mode: :rework).error.code).to eq("R422-TICKET-006")
        expect(workflow.reload.autopilot_approved_at).to be_present
      end

      it "stays out of reach once delivered to staging" do
        workflow.update!(closer_staging_completed_at: Time.current)
        stop!

        expect(reject(mode: :rework).error.code).to eq("R422-TICKET-006")
      end

      it "cannot be set aside from here" do
        stop!

        expect(reject(mode: :hold).error.code).to eq("R422-TICKET-006")
      end

      it "keeps a safety stop" do
        stop!(kind: Agents::Workflows::SafetyStop::KIND)

        expect(reject(mode: :rework).error.code).to eq("R409-WORKFLOW-020")
        expect(workflow.reload.autopilot_approved_at).to be_present
      end

      it "changes nothing when the stop is lifted before the lock" do
        stop!
        allow(ticket).to receive(:lock!).and_wrap_original do |original, *args|
          Agents::Workflow.where(id: workflow.id).update_all(blocked_at: nil, blocked_phase: nil, blocked_kind: nil)
          original.call(*args)
        end

        expect(reject(mode: :rework).error.code).to eq("R422-TICKET-006")
        expect(workflow.reload.autopilot_approved_at).to be_present
      end
    end

    # R-3 — only a person's Unblock lifts a safety stop.
    it "su una lavorazione ferma per sicurezza non cambia niente" do
      approvato!
      Agents::Workflows::SafetyStop.call(workflow:, reason: "push forzato su main", actor_name: "host")

      result = reject(mode: :rework)

      expect(result).to be_err
      expect(result.error.code).to eq("R409-WORKFLOW-020")
      expect(ticket.reload.status).to eq(in_review)
      expect(workflow.reload).to have_attributes(blocked_kind: Agents::Workflows::SafetyStop::KIND,
                                                 autopilot_approved_at: be_present)
    end

    it "con una macchina che sta rilasciando non cambia niente" do
      approvato!
      create(:agent_attempt, workflow:, phase: "closer_staging", status: :running)

      result = reject(mode: :rework)

      expect(result).to be_err
      expect(result.error.code).to eq("R409-WORKFLOW-021")
      expect(ticket.reload.status).to eq(in_review)
      expect(workflow.reload.autopilot_approved_at).to be_present
    end

    it "con le versioni del deposito illeggibili non cambia niente" do
      in_attesa_del_via_libera!
      allow(Github::Client.new).to receive(:tags).and_raise(Github::Client::Error.new("giù", code: "R502-GITHUB-001"))

      result = reject(mode: :rework)

      expect(result).to be_err
      expect(result.error.code).to eq("R409-WORKFLOW-008")
      expect(ticket.reload.status).to eq(in_review)
      expect(workflow.reload.closer_staging_verified_at).to be_present
      expect(Agents::ReleaseAssignment.find_by(workflow:, execution_phase: "closer_staging").version)
        .to eq("v0.89.0-beta.1")
    end

    it "tutto in una transazione: se l'evento fallisce, il sì e il rilascio restano" do
      in_attesa_del_via_libera!
      allow(Ticketing::RecordActivity).to receive(:call).and_raise(ActiveRecord::RecordInvalid)

      expect { reject(mode: :rework) }.to raise_error(ActiveRecord::RecordInvalid)

      expect(ticket.reload.status).to eq(in_review)
      expect(workflow.reload).to have_attributes(autopilot_approved_at: be_present,
                                                 closer_staging_verified_at: be_present,
                                                 blocked_kind: Agents::Workflows::RequestProductionApproval::KIND)
      expect(Agents::ReleaseAssignment.find_by(workflow:, execution_phase: "closer_staging").version)
        .to eq("v0.89.0-beta.1")
    end

    # Open point of the plan: setting it aside after the yes starts no machine.
    it "messo da parte dopo il sì: nessuna macchina riparte" do
      in_attesa_del_via_libera!
      probe = workflow.probes.create!(kind: "deploy_smoke", bound_at: 5.minutes.ago, next_check_at: 1.minute.ago,
                                      expected: { "version" => "v0.89.0-beta.1", "sha" => "a" * 40 })
      before = workflow.reload.attributes

      expect { expect(reject(mode: :hold)).to be_ok }.not_to change(Agents::Attempt, :count)

      expect(workflow.reload.attributes).to eq(before)
      expect(workflow.ready_execution_phase).to be_nil
      expect(probe.reload.closed_at).to be_nil
      expect(Agents::ReleaseAssignment.find_by(workflow:, execution_phase: "closer_staging").version)
        .to eq("v0.89.0-beta.1")
      expect(Ticketing::Event.last.data).not_to have_key("approval_withdrawn")
    end

    # CYRA-1135 — the same treatment of the notes on the path that redoes approved work.
    describe "note sulle righe" do
      let!(:note) { create(:ticket_review_note, ticket:) }

      it "rifatto dopo il sì: le note partono con il rifiuto, nella stessa transazione" do
        approvato!

        expect(reject(mode: :rework)).to be_ok

        expect(note.reload).to be_sent
        expect(note.sent_event_id).to eq(Ticketing::Event.where(ticket:, action: "review_rejected").last.id)
      end

      it "se il rifiuto torna indietro, le note restano da inviare" do
        in_attesa_del_via_libera!
        allow(Ticketing::RecordActivity).to receive(:call).and_raise(ActiveRecord::RecordInvalid)

        expect { reject(mode: :rework) }.to raise_error(ActiveRecord::RecordInvalid)

        expect(note.reload).not_to be_sent
      end

      it "se la lavorazione è cambiata nel frattempo, le note restano da inviare" do
        approvato!
        create(:agent_attempt, workflow:, phase: "closer_staging", status: :running)

        expect(reject(mode: :rework)).to be_err
        expect(note.reload).not_to be_sent
      end

      it "messo da parte dopo il sì: le note restano da inviare" do
        in_attesa_del_via_libera!

        expect(reject(mode: :hold)).to be_ok
        expect(note.reload).not_to be_sent
      end
    end
  end

  # CYRA-1404 — a delivery set aside for a person: the ticket left the review status, the workflow still waits
  # on the delivery. Sending it back to the machine is the rejection it can still take.
  describe "verified delivery outside review" do
    let(:workflow) { ticket.agent_workflow }
    let!(:note) { create(:ticket_review_note, ticket:) }

    before do
      now = Time.current
      workflow.update!(triage_started_at: now, triaged_at: now, planned_at: now, approved_at: now,
                       autopilot_started_at: now, autopilot_completed_at: now, candidate_verified_at: now)
      ticket.update!(status: in_progress)
    end

    it "rework: the delivery goes back to the machine, the reason stays and the history records it" do
      candidate = create(:agent_delivery_candidate, :verified_passing, workflow:, organization: org)
      workflow.update!(review_candidate: candidate, candidate_verified_at: candidate.verified_at)
      expect(workflow.reload.phase).to eq("awaiting_autopilot_approval")

      expect { expect(reject(mode: :rework, delivery_key: workflow.delivery_key)).to be_ok }
        .to change(Ticketing::Comment, :count).by(1)

      expect(workflow.reload).to have_attributes(autopilot_started_at: nil, autopilot_completed_at: nil,
                                                 candidate_verified_at: nil)
      expect(workflow.ready_execution_phase).to eq("autopilot")
      expect(ticket.reload.status).to eq(in_progress)
      event = Ticketing::Event.where(ticket:, action: "review_rejected").last
      expect(event.data).to include("reason" => reason, "mode" => "rework")
      expect(event.data["delivery"]).to include("candidate_id" => candidate.id, "head_sha" => candidate.head_sha,
                                                "attempt_id" => candidate.attempt_id)
      expect(note.reload.sent_event_id).to eq(event.id)
    end

    it "preserves a hold recorded since the delivery was shown" do
      key = workflow.delivery_key
      ticket.update!(status: in_review)
      expect(reject(mode: :hold)).to be_ok

      expect(reject(mode: :rework, delivery_key: key).error.code).to eq("R409-WORKFLOW-021")
      expect(ticket.events.where(action: "review_rejected").sole.data["mode"]).to eq("hold")
      expect(workflow.reload.ready_execution_phase).to be_nil
    end

    it "keeps the review gate for ordinary rework callers" do
      expect(reject(mode: :rework).error.code).to eq("R422-TICKET-006")
      expect(workflow.reload.phase).to eq("awaiting_autopilot_approval")
    end

    it "does not restart a replacement delivery on the same workflow" do
      key = workflow.delivery_key
      workflow.update!(candidate_verified_at: 1.minute.from_now)

      expect(reject(mode: :rework, delivery_key: key).error.code).to eq("R409-WORKFLOW-021")
      expect(workflow.reload.phase).to eq("awaiting_autopilot_approval")
      expect(note.reload).not_to be_sent
    end

    it "hold: it is already set aside, so nothing changes" do
      expect { @result = reject(mode: :hold) }.not_to change(Ticketing::Event, :count)

      expect(@result.error.code).to eq("R422-TICKET-006")
      expect(workflow.reload.phase).to eq("awaiting_autopilot_approval")
      expect(note.reload).not_to be_sent
    end

    # R-1 — two clicks at once: the second finds the phase already back in the queue.
    it "a second rejection arriving with the first sends nothing back again" do
      allow(workflow).to receive(:lock!).and_wrap_original do |original, *args|
        workflow.send_phase_back_to_work!("autopilot")
        original.call(*args)
      end
      allow(ticket).to receive(:agent_workflow).and_return(workflow)

      expect { @result = reject(mode: :rework, delivery_key: workflow.delivery_key) }.not_to change(Ticketing::Event, :count)

      expect(@result.error.code).to eq("R409-WORKFLOW-021")
      expect(note.reload).not_to be_sent
    end

    # A close that lands between the first look and the locks: the ticket is not reopened and the delivery
    # and the notes stay as they were.
    it "a ticket closed meanwhile is not reopened by sending the work back" do
      done = create(:ticket_status, :done, organization: org)
      allow(ticket).to receive(:lock!).and_wrap_original do |original, *args|
        Ticketing::Ticket.where(id: ticket.id).update_all(status_id: done.id)
        original.call(*args)
      end

      expect { @result = reject(mode: :rework, delivery_key: workflow.delivery_key) }.not_to change(Ticketing::Event, :count)

      expect(@result.error.code).to eq("R409-WORKFLOW-013")
      expect(workflow.reload).to have_attributes(phase: "awaiting_autopilot_approval",
                                                 autopilot_completed_at: be_present,
                                                 candidate_verified_at: be_present)
      expect(workflow.ready_execution_phase).to be_nil
      expect(note.reload).not_to be_sent
    end

    it "work not yet delivered stays out of reach while the ticket is out of review" do
      workflow.update!(candidate_verified_at: nil)

      expect(reject(mode: :rework, delivery_key: workflow.delivery_key).error.code).to eq("R422-TICKET-006")
      expect(workflow.reload.autopilot_completed_at).to be_present
    end
  end

  it "su un ticket senza lavorazione automatica il rifiuto resta quello di prima" do
    plain = create(:ticket, organization: org, project: project, status: in_review)

    result = described_class.call(organization: org, ticket: plain, reason: reason, actor: actor,
                                  mode: :rework)

    expect(result).to be_ok
    expect(plain.reload.status).to eq(in_progress)
    expect(plain.agent_workflow).to be_nil
  end

  describe "guard" do
    it "ticket non in review → err R422-TICKET-006, nessuna mutazione" do
      ticket.update!(status: in_progress)
      expect { @result = reject }.to not_change(Ticketing::Event, :count)
        .and not_change(Ticketing::Comment, :count)
      expect(@result).to be_err
      expect(@result.error.code).to eq("R422-TICKET-006")
      expect(ticket.reload.status).to eq(in_progress)
    end

    it "reason blank → err R422-TICKET-007, nessuna mutazione" do
      [ nil, "", "   " ].each do |blank|
        result = reject(reason: blank)
        expect(result).to be_err
        expect(result.error.code).to eq("R422-TICKET-007")
      end
      expect(ticket.reload.status).to eq(in_review)
      expect(Ticketing::Comment.count).to eq(0)
    end

    it "nessun candidato in_progress non-gate → err R422-TICKET-008" do
      in_progress.destroy!
      result = reject
      expect(result).to be_err
      expect(result.error.code).to eq("R422-TICKET-008")
      expect(ticket.reload.status).to eq(in_review)
    end

    # CYRA-389 — la motivazione non è più tenuta dentro il tetto del commento, ma un tetto ce l'ha
    # (quello del resoconto, che è il posto in cui finisce): serve a fermare chi ci scarichi un diff
    # intero, non chi scrive una motivazione. Il guard sta PRIMA della transazione: chi supera il
    # tetto riceve un errore col testo ancora in mano, invece di un respingimento a metà.
    it "motivazione oltre il tetto del resoconto → err R422-TICKET-018, nessuna mutazione" do
      result = reject(reason: "x" * (Ticketing::Constants::REVIEW_REASON_MAX_CHARS + 1))

      expect(result).to be_err
      expect(result.error.code).to eq("R422-TICKET-018")
      expect(ticket.reload.status).to eq(in_review)
      expect(Ticketing::Comment.count).to eq(0)
      expect(Ticketing::Report.count).to eq(0)
    end
  end

  # CYRA-389 — chi respinge un lavoro consegnato scrive la cosa più importante del gesto, e il tetto
  # del commento (240 caratteri) è la misura di un messaggio breve, non di una motivazione. Prima di
  # questo blocco una motivazione lunga finiva in un warn nei log: restava solo nel jsonb dell'evento,
  # che nessuna pagina mostra, quindi il perché del respingimento usciva dal prodotto.
  describe "dove finisce la motivazione" do
    # 25 caratteri × 20 = 500, ben oltre il tetto del commento e ben sotto quello del resoconto.
    let(:long_reason) { "Il caso limite non va. " * 25 }

    it "una motivazione breve resta un commento in discussione, come prima" do
      expect { reject }.to change(Ticketing::Comment, :count).by(1)
        .and not_change(Ticketing::Report, :count)

      expect(Ticketing::Comment.last.body).to eq(reason)
    end

    it "una motivazione lunga diventa una versione del resoconto, per intero" do
      expect { reject(reason: long_reason) }.to change(Ticketing::Report, :count).by(1)

      report = ticket.reload.current_report
      expect(report.body).to eq(long_reason.strip)
      expect(report).to be_source_review_rejection
      expect(report.author).to eq(actor)
    end

    # In discussione non resta il vuoto: la riga di servizio dice che il resoconto è cambiato, che è
    # il rimando al posto dove leggere. È la stessa riga che il prodotto scrive già per un resoconto
    # nuovo, quindi non c'è un secondo posto da imparare.
    it "in discussione resta la riga di servizio che rimanda al resoconto" do
      expect { reject(reason: long_reason) }.to change(Ticketing::Comment, :count).by(1)

      comment = Ticketing::Comment.last
      expect(comment.body).to eq(I18n.t("ticketing.reports.service_line.review_rejection"))
      expect(comment.body.length).to be <= Ticketing::Constants::COMMENT_MAX_CHARS
      expect(comment).to be_kind_service
    end

    it "la motivazione lunga resta anche nell'evento, per l'audit" do
      reject(reason: long_reason)

      expect(Ticketing::Event.last.data["reason"]).to eq(long_reason.strip)
    end

    # Stesso patto del commento non creabile: il respingimento è già committato e la motivazione è
    # nell'evento — un resoconto non scrivibile non lo annulla.
    it "il respingimento sopravvive a un resoconto non scrivibile" do
      allow(Ticketing::RecordReport).to receive(:call)
        .and_return(Result.err(AppError.new("boom", code: "R422-REPORT-001")))

      result = reject(reason: long_reason)

      expect(result).to be_ok
      expect(ticket.reload.status).to eq(in_progress)
      expect(Ticketing::Event.last.data["reason"]).to eq(long_reason.strip)
    end
  end

  it "rollback atomico: se l'evento fallisce, status invariato e nessun commento" do
    allow(Ticketing::RecordActivity).to receive(:call).and_raise(ActiveRecord::RecordInvalid)
    expect { reject }.to raise_error(ActiveRecord::RecordInvalid)
    expect(ticket.reload.status).to eq(in_review)
    expect(Ticketing::Comment.count).to eq(0)
  end

  it "il rifiuto sopravvive a un commento non creabile (reason già nell'evento)" do
    allow(Ticketing::AddComment).to receive(:call)
      .and_return(Result.err(AppError.new("boom", code: "R422-COMMENT-001")))
    result = reject
    expect(result).to be_ok
    expect(ticket.reload.status).to eq(in_progress)
    expect(Ticketing::Event.last.data["reason"]).to eq(reason)
  end

  describe "broadcast realtime (post-commit)" do
    let(:board_stream) { Realtime::Streams.project_board(ticket.project) }
    let(:card_id) { "ticketing_ticket_#{ticket.id}" }

    it "manda un refresh sulla board del progetto, senza HTML della card (CYRA-257)" do
      seen = []
      expect { reject }.to have_broadcasted_to(board_stream).exactly(:once).with { |html| seen << html }

      expect(seen.first).to include(%(action="refresh"))
      expect(seen.first).not_to include(card_id, ticket.title)
    end

    it "guard fallito → nessun broadcast" do
      ticket.update!(status: in_progress)
      expect { reject }.not_to have_broadcasted_to(board_stream)
    end
  end
end
