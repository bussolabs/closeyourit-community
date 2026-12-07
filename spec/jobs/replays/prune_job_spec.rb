# frozen_string_literal: true

require "rails_helper"

RSpec.describe Replays::PruneJob, type: :job do
  include ActiveJob::TestHelper

  let(:project) { create(:project) }

  def session_at(replay_session_id, created_at)
    session = project.replay_sessions.create!(replay_session_id:, started_at: created_at)
    gz = ActiveSupport::Gzip.compress("[]")
    session.chunks.attach(io: StringIO.new(gz), filename: "#{replay_session_id}-0.json.gz",
                          content_type: "application/gzip")
    session.update_column(:created_at, created_at)
    session
  end

  def chunk_blob(created_at)
    blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(ActiveSupport::Gzip.compress("[]")), filename: "orphan-0.json.gz",
                                                  content_type: "application/gzip", metadata: { replay_uncompressed_bytes: 2 })
    blob.update_column(:created_at, created_at)
    blob
  end

  def statements_of_a_run
    statements = []
    subscriber = ->(_name, _start, _finish, _id, data) { statements << data[:sql] unless data[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { described_class.perform_now }
    statements
  end

  it "elimina le sessioni oltre la retention di default e stacca gli attachment" do
    old = session_at("old", 40.days.ago)
    recent = session_at("new", 5.days.ago)

    expect { described_class.perform_now }.to change(Replays::Session, :count).by(-1)
    expect(Replays::Session.exists?(recent.id)).to be(true)
    expect(Replays::Session.exists?(old.id)).to be(false)
    expect(ActiveStorage::Attachment.where(record_type: "Replays::Session", record_id: old.id)).to be_empty
  end

  it "rispetta la retention custom del progetto (pref più lunga → non pota)" do
    project.update!(replay_retention_days: 90)
    session_at("old", 40.days.ago)

    expect { described_class.perform_now }.not_to change(Replays::Session, :count)
  end

  # CYRA-1271 — AC-1: le istruzioni sul database non crescono con il numero di sessioni scadute.
  it "pota a gruppi: 10 o 30 sessioni scadute costano le stesse istruzioni" do
    10.times { |i| session_at("a#{i}", 40.days.ago) }
    few = statements_of_a_run
    30.times { |i| session_at("b#{i}", 40.days.ago) }
    many = statements_of_a_run

    expect(Replays::Session.count).to eq(0)
    expect(many.size).to eq(few.size)
    expect(many.count { |sql| sql.start_with?("DELETE FROM \"replays_sessions\"") }).to eq(1)
  end

  # CYRA-1271 — AC-2: sessioni, collegamenti, schede e file spariscono; i file solo dopo il commit.
  it "cancella i file dei chunk con un lavoro a parte, accodato dopo il commit" do
    olds = Array.new(3) { |i| session_at("old#{i}", 40.days.ago) }
    blobs = olds.flat_map { |session| session.chunks.map(&:blob) }

    described_class.perform_now
    expect(Replays::PurgeChunksJob).to have_been_enqueued.with(match_array(blobs.map(&:id))).on_queue("default")
    expect(ActiveStorage::Attachment.where(record_type: "Replays::Session")).to be_empty

    perform_enqueued_jobs
    expect(ActiveStorage::Blob.where(id: blobs.map(&:id))).to be_empty
    blobs.each { |blob| expect(blob.service.exist?(blob.key)).to be(false) }
  end

  # CYRA-1271 — AC-5: se lo storage rifiuta, la scheda resta e il purge si ritenta.
  it "tiene la scheda del blob quando la cancellazione del file fallisce, e la ritenta" do
    blob = session_at("old", 40.days.ago).chunks.first.blob
    described_class.perform_now
    service = ActiveStorage::Blob.services.fetch(blob.service_name)
    allow(service).to receive(:delete).and_raise(RuntimeError, "storage down")

    expect { perform_enqueued_jobs }.to raise_error(RuntimeError, "storage down")
    expect(ActiveStorage::Blob.exists?(blob.id)).to be(true)
    expect(service.exist?(blob.key)).to be(true)

    allow(service).to receive(:delete).and_call_original
    Replays::PurgeChunksJob.perform_now([ blob.id ])
    expect(ActiveStorage::Blob.exists?(blob.id)).to be(false)
    expect(service.exist?(blob.key)).to be(false)
    expect { Replays::PurgeChunksJob.perform_now([ blob.id ]) }.not_to raise_error
  end

  it "riaccoda il purge dei chunk rimasti senza sessione, non quelli appena caricati" do
    orphan = chunk_blob(2.days.ago)
    uploading = chunk_blob(1.minute.ago)

    described_class.perform_now

    expect(Replays::PurgeChunksJob).to have_been_enqueued.with([ orphan.id ])
    expect(Replays::PurgeChunksJob).not_to have_been_enqueued.with([ uploading.id ])
  end
end
