# frozen_string_literal: true

require "rails_helper"

# CYRA-211 — Il job legge il payload dalla staging effimera (in coda viaggia solo l'id) e la cancella
# una volta persistito.
RSpec.describe Errors::IngestJob, type: :job do
  include ActiveJob::TestHelper

  let(:project) { create(:project) }

  it "retries the staged job after a post-write failure without incrementing occurrences again" do
    Errors::Ingest::Enqueue.call(project: project, payload: { "message" => "boom" })
    queued = ActiveJob::Base.queue_adapter.enqueued_jobs.find { |entry| entry[:job] == described_class }.deep_dup
    args = ActiveJob::Arguments.deserialize(queued.fetch(:args)).first
    allow(Errors::Ingest::Record).to receive(:call).and_wrap_original do |original, **kwargs|
      original.call(**kwargs)
      raise "failure after write"
    end
    expect { described_class.perform_now(**args) }.to raise_error("failure after write")
    expect(Errors::IngestPayload.exists?(args.fetch(:payload_id))).to be(true)
    expect(project.error_events.count).to eq(1)
    expect(project.error_groups.sole.events_count).to eq(1)

    allow(Errors::Ingest::Record).to receive(:call).and_call_original
    described_class.perform_now(**ActiveJob::Arguments.deserialize(queued.fetch(:args)).first)
    expect(project.error_events.count).to eq(1)
    expect(project.error_groups.sole.events_count).to eq(1)
    expect(Errors::IngestPayload.exists?(args.fetch(:payload_id))).to be(false)
  end

  it "keeps identical events distinct and preserves explicit identifiers across two attempts" do
    base = { "message" => "same error" }
    payloads = [ base, base.deep_dup, base.merge("event_id" => nil),
                 base.merge("event_id" => ""), base.merge("event_id" => " "),
                 base.merge("event_id" => "provided") ]
    payloads.each { |payload| Errors::Ingest::Enqueue.call(project: project, payload: payload) }
    queued = ActiveJob::Base.queue_adapter.enqueued_jobs.select { |entry| entry[:job] == described_class }.deep_dup
    ids = Errors::IngestPayload.all.map { |row| row.payload.fetch("event_id") }
    expect(ids.uniq.size).to eq(6)
    expect(ids).to include("provided")
    allow(Errors::Ingest::Record).to receive(:call).and_wrap_original do |original, **kwargs|
      original.call(**kwargs)
      raise "failure after write"
    end
    queued.each do |entry|
      args = ActiveJob::Arguments.deserialize(entry.fetch(:args)).first
      expect { described_class.perform_now(**args) }.to raise_error("failure after write")
    end
    expect(project.error_events.count).to eq(6)
    expect(project.error_groups.sole.events_count).to eq(6)
    allow(Errors::Ingest::Record).to receive(:call).and_call_original
    queued.each do |entry|
      described_class.perform_now(**ActiveJob::Arguments.deserialize(entry.fetch(:args)).first)
    end
    expect(project.error_events.pluck(:event_id)).to match_array(ids)
    expect(project.error_groups.sole.events_count).to eq(6)
    expect(Errors::IngestPayload.count).to eq(0)
  end

  it "persists an incomplete event before deleting staging and deduplicates repeated delivery" do
    payload = { "event_id" => "incomplete", "exception" => { "values" => [ {} ] } }
    staged = Errors::Ingest::Enqueue.call(project: project, payload: payload)
    allow_any_instance_of(Errors::IngestPayload).to receive(:destroy).and_wrap_original do |original|
      expect(project.error_events.find_by!(event_id: "incomplete").group.title).to eq("Error")
      original.call
    end

    perform_enqueued_jobs only: described_class

    expect(Errors::IngestPayload.exists?(staged.id)).to be(false)
    perform_enqueued_jobs only: described_class do
      Errors::Ingest::Enqueue.call(project: project, payload: payload)
    end
    expect(project.error_events.count).to eq(1)
    expect(project.error_groups.sole.events_count).to eq(1)
  end

  def stage(event_id: "e1")
    Errors::IngestPayload.create!(
      project: project,
      payload: { "event_id" => event_id, "level" => "error", "message" => "boom" }
    )
  end

  it "persiste l'evento via Record leggendo il payload dalla staging" do
    staged = stage
    expect { described_class.perform_now(payload_id: staged.id) }
      .to change(Errors::Event, :count).by(1)
    expect(project.error_groups.count).to eq(1)
  end

  it "cancella la riga di staging dopo aver persistito (transitoria)" do
    staged = stage
    described_class.perform_now(payload_id: staged.id)
    expect(Errors::IngestPayload.exists?(staged.id)).to be(false)
  end

  it "staging assente (già processata o potata) → no-op idempotente, nessun errore" do
    expect { described_class.perform_now(payload_id: SecureRandom.uuid) }
      .not_to change(Errors::Event, :count)
  end

  it "è idempotente: stesso event_id due volte → un solo evento" do
    described_class.perform_now(payload_id: stage(event_id: "dup").id)
    expect { described_class.perform_now(payload_id: stage(event_id: "dup").id) }
      .not_to change(Errors::Event, :count)
  end

  it "progetto cancellato prima del processing → nessun evento, staging rimossa a cascata" do
    staged = stage
    project.destroy

    expect(Errors::IngestPayload.exists?(staged.id)).to be(false)   # ON DELETE CASCADE
    expect { described_class.perform_now(payload_id: staged.id) }
      .not_to change(Errors::Event, :count)
  end

  # Deploy rolling: un job accodato con la firma vecchia (project_id + payload inline) da un web non
  # ancora aggiornato deve essere processato lo stesso, senza ArgumentError né perdita dell'evento.
  describe "retrocompat firma pre-CYRA-211" do
    it "firma vecchia (project_id + payload) persiste l'evento senza passare dalla staging" do
      expect do
        described_class.perform_now(
          project_id: project.id,
          payload: { "event_id" => "legacy", "level" => "error", "message" => "boom" }
        )
      end.to change(Errors::Event, :count).by(1)
      expect(project.error_groups.count).to eq(1)
      expect(Errors::IngestPayload.count).to eq(0)
    end

    it "firma vecchia con progetto inesistente → scarta senza errore" do
      expect { described_class.perform_now(project_id: SecureRandom.uuid, payload: { "event_id" => "x" }) }
        .not_to change(Errors::Event, :count)
    end
  end
end
