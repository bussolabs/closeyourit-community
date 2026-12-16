# frozen_string_literal: true

require "rails_helper"

# CYEM-2 · Quando il servizio di embedding non risponde, ricerca semantica, collegamenti e
# deduplica smettono di funzionare in silenzio: nessun errore a schermo, nessun avviso. È già
# successo ed è durato un giorno e mezzo. Lo smoke esistente gira DENTRO il container e prova
# solo che il servizio parli a se stesso, quindi non può accorgersi che il guasto sta nel
# percorso fra chi chiede e chi risponde. Questo job chiama il servizio dalla stessa strada che
# usano le feature vere.
RSpec.describe Embeddings::CheckServiceHealthJob do
  it "uses the shared durable report for explicit outages without logging every attempt" do
    error = Ai::Embedding::Client::Unavailable.new("down", code: "R502-AI-001").to_app_error
    allow(Embeddings::EmbedText).to receive(:call).and_return(Result.err(error))
    allow(Rails.logger).to receive(:error)
    job = described_class.new
    job.exception_executions = { [ TransientFailure ].to_s => ApplicationJob::AI_OUTAGE_ATTEMPTS - 1 }

    expect { job.perform_now }.not_to have_enqueued_job(Alerting::EvaluateJob)
    expect { described_class.perform_now }.not_to have_enqueued_job(Alerting::EvaluateJob)
    expect(Rails.logger).not_to have_received(:error)
    expect(Ai::OutageReport.count).to eq(1)
  end

  let(:organization) { create(:organization) }

  # CYRA-875: the alert goes to the gods' organization only.
  before { create(:account, god: true).tap { |a| create(:membership, account: a, organization: organization) } }

  context "quando il servizio risponde" do
    before do
      allow(Embeddings::EmbedText).to receive(:call).and_return(
        Result.ok(Array.new(Ai::Constants::EMBEDDING_DIMENSIONS, 0.1))
      )
    end

    it "non logga e non avvisa nessuno" do
      allow(Rails.logger).to receive(:error)

      expect { described_class.perform_now }.not_to have_enqueued_job(Alerting::EvaluateJob)
      expect(Rails.logger).not_to have_received(:error)
    end
  end

  context "quando il servizio non risponde" do
    let(:failure) do
      Result.err(AppError.new("connessione rifiutata", code: "R502-AI-001", status: :bad_gateway))
    end

    before { allow(Embeddings::EmbedText).to receive(:call).and_return(failure) }

    it "logga il codice dell'errore, così il degrado silenzioso diventa visibile nei log" do
      allow(Rails.logger).to receive(:error)

      described_class.perform_now

      expect(Rails.logger).to have_received(:error).with(a_string_including("R502-AI-001"))
    end

    it "alerts the god's organization" do
      expect { described_class.perform_now }
        .to have_enqueued_job(Alerting::EvaluateJob)
        .with(hash_including(event_type: "embedding_down", organization_id: organization.id))
    end

    it "usa la stessa strada delle feature vere: passa da EmbedText, non da un ping al servizio" do
      described_class.perform_now

      expect(Embeddings::EmbedText).to have_received(:call).with(hash_including(text: an_instance_of(String)))
    end
  end

  context "a complete outage and recovery cycle" do
    include ActiveJob::TestHelper

    let(:cache) { ActiveSupport::Cache::MemoryStore.new }
    let(:failure) { Result.err(AppError.new("connessione rifiutata", code: "R502-AI-001", status: :bad_gateway)) }
    let(:success) { Result.ok(Array.new(Ai::Constants::EMBEDDING_DIMENSIONS, 0.1)) }

    def alerts = enqueued_jobs.count { |job| job["job_class"] == "Alerting::EvaluateJob" }

    before { allow(Rails).to receive(:cache).and_return(cache) }

    it "alerts once across consecutive failed checks" do
      allow(Embeddings::EmbedText).to receive(:call).and_return(failure)

      4.times { described_class.perform_now }

      expect(alerts).to eq(1)
      expect(cache.read(described_class::DOWN_KEY)).to be(true)
    end

    it "renews the legacy notification after a day" do
      allow(Embeddings::EmbedText).to receive(:call).and_return(failure)
      described_class.perform_now

      travel_to(25.hours.from_now) { 2.times { described_class.perform_now } }

      expect(alerts).to eq(2)
    end

    it "starts embedding recovery once when the service returns" do
      allow(Embeddings::EmbedText).to receive(:call).and_return(failure)
      described_class.perform_now
      allow(Embeddings::EmbedText).to receive(:call).and_return(success)

      expect { described_class.perform_now }
        .to have_enqueued_job(Ticketing::BackfillEmbeddingsJob)
        .and have_enqueued_job(Errors::BackfillEmbeddingsJob)
        .and have_enqueued_job(Knowledge::BackfillEmbeddingsJob)
        .and have_enqueued_job(Ideas::BackfillEmbeddingsJob)
        .and have_enqueued_job(Helpdesk::BackfillEmbeddingsJob)
        .and have_enqueued_job(Wikitech::BackfillEmbeddingsJob)
      expect(cache.read(described_class::DOWN_KEY)).to be_nil

      expect { described_class.perform_now }.not_to have_enqueued_job(Ticketing::BackfillEmbeddingsJob)
    end

    it "does not recover when the service never failed" do
      allow(Embeddings::EmbedText).to receive(:call).and_return(success)

      expect { described_class.perform_now }.not_to have_enqueued_job(Ticketing::BackfillEmbeddingsJob)
    end

    it "uses recovery jobs registered in recurring.yml" do
      scheduled = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production")
                      .values.map { |task| task["class"] }

      expect(described_class::RECOVERY_JOBS - scheduled).to be_empty
    end
  end

  context "quando la funzione embeddings è spenta di proposito" do
    before do
      allow(Ai::Feature).to receive(:disabled?).with(:embeddings).and_return(true)
    end

    # Spegnere gli embedding è una scelta, non un guasto: svegliare qualcuno di notte per una
    # funzione disattivata di proposito è il modo più rapido per far ignorare gli avvisi veri.
    it "non avvisa nessuno" do
      expect { described_class.perform_now }.not_to have_enqueued_job(Alerting::EvaluateJob)
    end
  end
end
