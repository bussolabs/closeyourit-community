# frozen_string_literal: true

require "rails_helper"

# CYRA-713 — la politica di ritentativo che tutti i lavori in background ereditano. Il job di prova
# è definito qui e non pescato dal dominio di proposito: ciò che si misura è ApplicationJob, non il
# lavoro che ci gira dentro.
RSpec.describe ApplicationJob do
  include ActiveJob::TestHelper

  before do
    stub_const("ProbeJob", Class.new(described_class) do
      queue_as :default

      # L'errore lo sceglie l'esempio; il contatore dice quante volte il lavoro è stato davvero
      # eseguito, che è il numero che questa lavorazione tiene sotto controllo.
      class << self
        attr_accessor :error, :runs
      end
      self.runs = 0

      def perform(_marker)
        self.class.runs += 1
        raise self.class.error
      end
    end)
  end

  def run_with(error)
    ProbeJob.error = error
    ProbeJob.perform_now("x")
  end

  describe "guasti che non guariscono da soli" do
    # Fallisce, non viene scartato: un difetto va visto. Scartarlo lascerebbe il lavoro nell'elenco
    # di quelli finiti bene, e nessuno saprebbe che non è successo niente.
    it "un difetto del programma fallisce subito, senza ritentativi" do
      expect { run_with(NoMethodError.new("undefined method `foo'")) }.to raise_error(NoMethodError)

      expect(ProbeJob.runs).to eq(1)
      expect(enqueued_jobs).to be_empty
    end

    it "un record che non passa le validazioni fallisce subito" do
      error = ActiveRecord::RecordInvalid.new(Ticketing::Ticket.new)

      expect { run_with(error) }.to raise_error(ActiveRecord::RecordInvalid)
      expect(enqueued_jobs).to be_empty
    end

    it "un errore di dominio definitivo fallisce subito" do
      expect { run_with(AppError.new("testo vuoto", code: "R422-AI-002")) }.to raise_error(AppError)

      expect(enqueued_jobs).to be_empty
    end
  end

  describe "guasti passeggeri" do
    it "un timeout di rete viene ritentato" do
      expect { run_with(Net::ReadTimeout.new) }.not_to raise_error

      expect(enqueued_jobs.size).to eq(1)
      expect(enqueued_jobs.first["job_class"]).to eq("ProbeJob")
    end

    it "la contesa sul database viene ritentata" do
      expect { run_with(ActiveRecord::Deadlocked.new) }.not_to raise_error

      expect(enqueued_jobs.size).to eq(1)
    end

    it "il fornitore caduto viene ritentato" do
      expect { run_with(AppError.new("giù", code: "R502-AI-001", status: :bad_gateway)) }.not_to raise_error

      expect(enqueued_jobs.size).to eq(1)
    end

    # Il conto dei tentativi non cambia rispetto a prima: cambia solo che cosa ci finisce dentro.
    it "si ferma dopo i tentativi previsti e allora fallisce davvero" do
      ProbeJob.error = Net::ReadTimeout.new
      ProbeJob.perform_later("x")

      # A mano quello che farebbe il motore delle code: ogni giro consuma il lavoro in attesa e il
      # ritentativo torna in coda. All'ultimo l'errore esce, così il lavoro finisce fra i falliti.
      (described_class::MAX_ATTEMPTS - 1).times { ActiveJob::Base.execute(enqueued_jobs.shift) }
      expect { ActiveJob::Base.execute(enqueued_jobs.shift) }.to raise_error(Net::ReadTimeout)

      expect(ProbeJob.runs).to eq(described_class::MAX_ATTEMPTS)
      expect(enqueued_jobs).to be_empty
    end
  end

  describe "durable AI outages" do
    before do
      stub_const("AiProbeJob", Class.new(described_class) do
        class << self
          attr_accessor :failure, :runs
        end
        self.runs = 0
        wait_out_ai_outage

        def perform(_marker)
          self.class.runs += 1
          raise self.class.failure if self.class.failure
        end
      end)
      allow(CloseYourIt).to receive(:capture_exception)
    end

    let(:outage) do
      Ai::ServiceUnavailable.new("down", code: "R503-LLM-001", status: :service_unavailable,
                                organization_key: "platform", service: "llm")
    end

    def exhaust(marker = "x")
      AiProbeJob.failure = outage
      AiProbeJob.perform_later(marker)
      ApplicationJob::AI_OUTAGE_ATTEMPTS.times { ActiveJob::Base.execute(enqueued_jobs.shift) }
    end

    it "backs off with jitter and never exceeds an hour" do
      waits = (1..6).map { |n| described_class::AI_OUTAGE_WAIT.call(n) }
      expect(waits.each_cons(2).all? { |a, b| b > a }).to be(true)
      expect(described_class::AI_OUTAGE_WAIT.call(10_000)).to be_between(55.minutes, 1.hour)
    end

    it "keeps every job past initial exhaustion and records one shared incident" do
      20.times { |n| exhaust(n.to_s) }

      expect(Ai::WorkItem.where(state: "deferred").count).to eq(20)
      expect(Ai::Outage.where.not(reported_at: nil).count).to eq(1)
      expect(enqueued_jobs).to be_empty
    end

    it "resumes serialized work after eight days and queue failure pruning" do
      exhaust
      payload = Ai::WorkItem.find_by!(state: "deferred").payload.deep_dup
      expect(payload.fetch("job_class")).to eq("AiProbeJob")
      AiProbeJob.failure = nil

      travel 8.days do
        Jobs::PruneFailedExecutionsJob.perform_now
        Ai::ResumeDeferredWorkJob.perform_now
        ActiveJob::Base.execute(enqueued_jobs.shift)
      end

      expect(Ai::WorkItem.find_by!(job_id: payload.fetch("job_id")).state).to eq("completed")
      expect(AiProbeJob.runs).to eq(ApplicationJob::AI_OUTAGE_ATTEMPTS + 1)
      ActiveJob::Base.execute(payload)
      expect(AiProbeJob.runs).to eq(ApplicationJob::AI_OUTAGE_ATTEMPTS + 1)
    end

    it "does not enqueue recoveries while the original job is waiting" do
      AiProbeJob.failure = outage
      AiProbeJob.perform_now("x")
      expect { AiProbeJob.perform_later("x") }.not_to change(enqueued_jobs, :size)
      (ApplicationJob::AI_OUTAGE_ATTEMPTS - 1).times { ActiveJob::Base.execute(enqueued_jobs.shift) }
      expect { AiProbeJob.perform_later("x") }.not_to change(enqueued_jobs, :size)
    end

    it "ignores a stale queue replay after recovery and a subsequent job with the same arguments" do
      exhaust
      stale = Ai::WorkItem.find_by!(state: "deferred").payload.deep_dup
      AiProbeJob.failure = nil
      ActiveJob::Base.execute(stale.deep_dup)
      AiProbeJob.perform_now("x")

      expect { ActiveJob::Base.execute(stale) }.not_to change(AiProbeJob, :runs)
    end

    it "does not commit partial work on an unexpected programming error" do
      allow_any_instance_of(AiProbeJob).to receive(:perform) do
        Ai::Outage.create!(organization_key: "interrupted", service: "llm")
        raise NoMethodError, "bug"
      end
      expect { AiProbeJob.perform_now("x") }.to raise_error(NoMethodError)
      expect(Ai::Outage.exists?(organization_key: "interrupted")).to be(false)
    end

    it "reports program defects immediately without retrying" do
      AiProbeJob.failure = NoMethodError.new("bug")
      expect { AiProbeJob.perform_now("x") }.to raise_error(NoMethodError)
      expect(enqueued_jobs).to be_empty
      expect(CloseYourIt).to have_received(:capture_exception).with(AiProbeJob.failure, handled: false)
    end

    it "reports rejected credentials once and blocks automatic recovery" do
      AiProbeJob.failure = AppError.new("rejected", code: "R502-LLM-002")
      expect { AiProbeJob.perform_now("x") }.to raise_error(AppError)
      expect { AiProbeJob.perform_later("x") }.not_to change(enqueued_jobs, :size)
      AiProbeJob.perform_now("x")
      expect(AiProbeJob.runs).to eq(1)
      expect(CloseYourIt).to have_received(:capture_exception).with(AiProbeJob.failure, handled: false).once
    end

    it "keeps the bounded general policy for errors not explicitly classified as outages" do
      AiProbeJob.failure = AppError.new("truncated", code: "R502-LLM-006")
      AiProbeJob.perform_later("x")
      (ApplicationJob::MAX_ATTEMPTS - 1).times { ActiveJob::Base.execute(enqueued_jobs.shift) }
      expect { ActiveJob::Base.execute(enqueued_jobs.shift) }.to raise_error(AppError)
      expect(Ai::Outage.count).to eq(0)
      expect(Ai::WorkItem.where(state: "deferred")).to be_empty
    end
  end

  describe "record sparito fra l'accodamento e l'esecuzione" do
    it "viene scartato invece di essere ritentato all'infinito" do
      # Va costruito dentro un rescue: il messaggio se lo prende dall'errore in corso.
      deserialization_error = begin
        raise ActiveRecord::RecordNotFound
      rescue ActiveRecord::RecordNotFound
        ActiveJob::DeserializationError.new
      end

      expect { run_with(deserialization_error) }.not_to raise_error
      expect(enqueued_jobs).to be_empty
    end
  end
end
