# frozen_string_literal: true

require "rails_helper"

# CYRA-847: un parere fallito durante un guasto del server AI non viene mai ritentato
# (R502-LLM-002 è definitivo), e il ticket resta senza parere per sempre.
RSpec.describe Ticketing::RecoverAgentEligibilityJob do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization: organization) }

  def create_ticket(status_trait = nil, **attributes)
    status = status_trait ? create(:ticket_status, status_trait, organization: organization)
                          : create(:ticket_status, organization: organization)
    create(:ticket, :team_created, organization: organization, project: project, status: status, **attributes)
  end

  # Il ticket "sano": valutato davvero, checksum allineato al contenuto.
  def mark_evaluated(ticket, advice: :allowed)
    ticket.update!(agent_eligibility_advice: advice,
                   agent_eligibility_checksum: Ticketing::AgentEligibilityText.checksum(ticket: ticket))
  end

  it "è coda :batch" do
    expect(described_class.new.queue_name).to eq("batch")
  end

  it "does not retry rejected credentials or consume the recovery quota with blocked work" do
    blocked = create_ticket
    ready = create_ticket
    allow(Ticketing::EvaluateAgentEligibility).to receive(:call)
      .and_return(Result.err(AppError.new("rejected", code: "R502-LLM-002")))
    expect { Ticketing::EvaluateAgentEligibilityJob.perform_now(ticket_id: blocked.id) }.to raise_error(AppError)
    stub_const("Ticketing::Constants::AGENT_ELIGIBILITY_RECOVERY_PER_RUN", 1)

    expect { described_class.perform_now }
      .to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob).with(ticket_id: ready.id).exactly(:once)
    expect { described_class.perform_now }
      .not_to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob).with(ticket_id: blocked.id)
  end

  it "riaccoda la valutazione di un ticket aperto rimasto senza parere" do
    ticket = create_ticket

    expect { described_class.perform_now }
      .to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob).with(ticket_id: ticket.id)
  end

  # CYRA-1197, CYRA-1219
  it "turns a waiting favourable advice into the decision with the supporter and the automatic go-ahead on" do
    project.update!(supporter_enabled: true, auto_go_ahead_enabled: true)
    ticket = create_ticket(title: "Sort the list by name")
    mark_evaluated(ticket)

    described_class.perform_now

    expect(ticket.reload.agent_eligibility).to eq("allowed")
  end

  it "leaves a waiting negative advice to a person" do
    project.update!(supporter_enabled: true, auto_go_ahead_enabled: true)
    ticket = create_ticket(title: "Sort the list by name")
    mark_evaluated(ticket, advice: :blocked)

    described_class.perform_now

    expect(ticket.reload.agent_eligibility).to eq("pending")
  end

  # CYRA-1458
  it "lets in a waiting ticket whose negative advice only names money, on the short route" do
    project.update!(auto_go_ahead_enabled: true, fast_lane: "code_first")
    ticket = create_ticket(title: "Show the paid total")
    Ticketing::SetAgentEligibility.call(ticket:, source: :automatic, eligibility: :blocked, reason: "It shows amounts.",
                                        risks: %w[payments_billing],
                                        checksum: Ticketing::AgentEligibilityText.checksum(ticket:))

    described_class.perform_now

    expect(ticket.reload.agent_eligibility).to eq("allowed")
  end

  it "does not approve an outdated favourable advice during recovery" do
    project.update!(supporter_enabled: true, auto_go_ahead_enabled: true)
    ticket = create_ticket(title: "Sort the list by name")
    mark_evaluated(ticket)
    ticket.update!(title: "Sort the list by date")

    described_class.perform_now

    expect(ticket.reload).to be_agent_eligibility_pending
  end

  it "leaves the decision to a person with the automatic go-ahead off" do
    project.update!(supporter_enabled: true, auto_go_ahead_enabled: false)
    ticket = create_ticket(title: "Sort the list by name")
    mark_evaluated(ticket)

    described_class.perform_now

    expect(ticket.reload.agent_eligibility).to eq("pending")
  end

  it "follows the automatic go-ahead's own switch on a project with the supporter off" do
    project.update!(supporter_enabled: false, auto_go_ahead_enabled: true)
    ticket = create_ticket(title: "Sort the list by name")
    mark_evaluated(ticket)

    described_class.perform_now

    expect(ticket.reload.agent_eligibility).to eq("allowed")
  end

  # AC-12 — the periodic round applies the same team rule as right after the advice.
  it "leaves a favourable advice on a help desk ticket to a person" do
    project.update!(auto_go_ahead_enabled: true)
    ticket = create_ticket(title: "Sort the list by name")
    ticket.update_columns(origin: "helpdesk")
    mark_evaluated(ticket)

    described_class.perform_now

    expect(ticket.reload.agent_eligibility).to eq("pending")
  end

  # AC-3 — without an advice the round asks again and never opens the ticket.
  it "gives no go-ahead to a ticket still without an advice" do
    project.update!(auto_go_ahead_enabled: true)
    ticket = create_ticket(title: "Sort the list by name")

    described_class.perform_now

    expect(ticket.reload.agent_eligibility).to eq("pending")
  end

  it "non tocca un ticket già valutato" do
    ticket = create_ticket
    mark_evaluated(ticket)

    expect { described_class.perform_now }
      .not_to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob)
  end

  # La decisione umana è sticky: chiedere un parere costerebbe una chiamata al modello per
  # un'informazione che non entra più in nessuna scelta.
  it "non tocca un ticket con decisione umana" do
    ticket = create_ticket
    ticket.update!(agent_eligibility: :allowed, agent_eligibility_source: :human)

    expect { described_class.perform_now }
      .not_to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob)
  end

  it "non tocca un ticket chiuso: non entra comunque nella coda degli agenti" do
    create_ticket(:done)

    expect { described_class.perform_now }
      .not_to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob)
  end

  # Il parere c'è, è solo vecchio: il ticket è visibile e una persona può decidere. Rivalutarlo qui
  # farebbe passare dal giro orario l'intera rivalutazione del parco dopo un bump del prompt.
  it "non tocca un ticket il cui parere esiste ma è vecchio" do
    ticket = create_ticket
    mark_evaluated(ticket)
    ticket.update!(title: "Titolo cambiato dopo la valutazione")

    expect { described_class.perform_now }
      .not_to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob)
  end

  describe "open deliveries with stale advice" do
    def open_delivery(state: :open, **workflow)
      create_ticket.tap do |ticket|
        mark_evaluated(ticket)
        ticket.update!(title: "Changed after assessment", agent_eligibility: :pending)
        create(:agent_workflow, ticket:, autopilot_started_at: 1.hour.ago, **workflow)
        create(:github_pull_request, ticket:, state:)
      end
    end

    it "queues one reassessment per delivery without granting stale advice" do
      project.update!(auto_go_ahead_enabled: true)
      ticket = open_delivery
      create(:github_pull_request, ticket:)
      expect { described_class.perform_now }
        .to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob).with(ticket_id: ticket.id).once
      expect(ticket.reload).to be_agent_eligibility_pending
    end

    it "reassesses a reopened delivery after the start marker was cleared" do
      ticket = open_delivery(approved_at: 2.hours.ago)
      ticket.agent_workflow.reopen_execution_phase!("autopilot")
      expect(ticket.agent_workflow.reload.autopilot_started_at).to be_nil
      expect { described_class.perform_now }
        .to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob).with(ticket_id: ticket.id).once
    end

    it "skips closed proposals, stopped deliveries, current advice and explicit decisions" do
      open_delivery(state: :closed)
      open_delivery(completed_at: Time.current)
      open_delivery(cancelled_at: Time.current)
      open_delivery(blocked_at: Time.current, blocked_phase: "autopilot", blocked_kind: "held_by_person", blocked_reason: "Hold")
      mark_evaluated(open_delivery)
      open_delivery.update!(agent_eligibility_source: :human, agent_eligibility: :blocked)
      open_delivery.update!(agent_eligibility_advice: :blocked)
      expect { described_class.perform_now }.not_to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob)
    end
  end

  # CYRA-1397 — a change took the go-ahead back while the work was under way: only a new advice gives it again,
  # and nothing else asks for one once the ticket left Open.
  describe "a ticket in progress whose go-ahead a change took back" do
    def withdrawn_in_progress(**attributes)
      create_ticket(:in_progress, title: "Bump tar", **attributes).tap do |ticket|
        mark_evaluated(ticket)
        ticket.update!(title: "Bump tar to 7.5.23", agent_eligibility: :pending, agent_eligibility_source: :automatic)
      end
    end

    it "rechecks current advice for an approved delivery and leaves unrelated work alone" do
      project.update!(auto_go_ahead_enabled: true)
      delivery = withdrawn_in_progress
      create(:agent_workflow, :closer_staging_completed, ticket: delivery)
      other = withdrawn_in_progress
      create(:agent_workflow, ticket: other)
      [ delivery, other ].each { |ticket| mark_evaluated(ticket) }

      expect { described_class.perform_now }.not_to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob)
      expect(delivery.reload).to be_agent_eligibility_allowed
      expect(other.reload).to be_agent_eligibility_pending
    end

    it "leaves stopped deliveries and manual decisions untouched" do
      project.update!(auto_go_ahead_enabled: true)
      stopped = withdrawn_in_progress
      create(:agent_workflow, :closer_staging_completed, ticket: stopped, blocked_at: Time.current,
             blocked_phase: "closer_production", blocked_kind: "held_by_person", blocked_reason: "Hold")
      manual = withdrawn_in_progress
      create(:agent_workflow, :closer_staging_completed, ticket: manual)
      [ stopped, manual ].each { |ticket| mark_evaluated(ticket) }
      manual.update!(agent_eligibility_source: :human, agent_eligibility: :blocked)

      described_class.perform_now
      expect(stopped.reload).to be_agent_eligibility_pending
      expect(manual.reload).to be_agent_eligibility_blocked
    end

    it "asks for the advice again" do
      ticket = withdrawn_in_progress

      expect { described_class.perform_now }
        .to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob).with(ticket_id: ticket.id)
    end

    it "leaves it alone when its advice is not favourable: a person reads it" do
      ticket = withdrawn_in_progress
      ticket.update!(agent_eligibility_advice: :blocked)

      expect { described_class.perform_now }
        .not_to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob)
    end

    # CYRA-1477 — the short route lets such a ticket in, so a comment must not leave it out of the queue for ever.
    it "asks again for a negative advice too on the short route" do
      project.update!(fast_lane: "code_first")
      ticket = withdrawn_in_progress
      ticket.update!(agent_eligibility_advice: :blocked)

      expect { described_class.perform_now }
        .to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob).with(ticket_id: ticket.id)
    end

    it "leaves a person's decision alone on the short route" do
      project.update!(fast_lane: "code_first")
      ticket = withdrawn_in_progress
      ticket.update!(agent_eligibility_source: :human, agent_eligibility_advice: :blocked)

      expect { described_class.perform_now }
        .not_to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob)
    end

    it "leaves it alone when its advice is current" do
      ticket = withdrawn_in_progress
      mark_evaluated(ticket)

      expect { described_class.perform_now }
        .not_to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob)
    end
  end

  describe "tetto per giro" do
    it "non accoda più ticket del tetto" do
      3.times { create_ticket }
      stub_const("Ticketing::Constants::AGENT_ELIGIBILITY_RECOVERY_PER_RUN", 2)

      expect { described_class.perform_now }
        .to have_enqueued_job(Ticketing::EvaluateAgentEligibilityJob).exactly(2).times
    end

    # Il primo backfill reale ha saturato il rate limit del fornitore in pochi secondi: i job del
    # giro partono cadenzati, non tutti insieme.
    it "cadenza gli accodamenti invece di lanciarli tutti nello stesso istante" do
      (Ticketing::Constants::AGENT_ELIGIBILITY_BACKFILL_PER_MINUTE + 1).times { create_ticket }

      described_class.perform_now

      waits = ActiveJob::Base.queue_adapter.enqueued_jobs
                             .select { |job| job[:job] == Ticketing::EvaluateAgentEligibilityJob }
                             .map { |job| job[:at] }
      expect(waits.compact.uniq.size).to be > 1
    end
  end

  describe "config/recurring.yml" do
    let(:entry) do
      raw = ERB.new(File.read(Rails.root.join("config/recurring.yml"))).result
      YAML.safe_load(raw, aliases: true).fetch("production")["recover_agent_eligibility"]
    end

    it "schedula il giro di recupero" do
      expect(entry).to be_present, "config/recurring.yml non schedula il recupero dei pareri mancanti"
      expect(entry["class"]).to eq(described_class.name)
      expect(entry["queue"]).to eq("batch")
    end
  end
end
