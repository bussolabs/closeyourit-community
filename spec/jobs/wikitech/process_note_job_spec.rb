# frozen_string_literal: true

require "rails_helper"

RSpec.describe Wikitech::ProcessNoteJob do
  let(:note) { create(:wikitech_note) }
  let(:godot) do
    Wikitech::ExtractEntries::Item.new(name: "Godot", repo_url: "https://github.com/godotengine/godot", summary: "Engine.",
                                       facts: [], categories: [], links: [], quote: nil)
  end

  it "runs on the low-priority AI lane" do
    expect(described_class.new.queue_name).to eq("ai")
  end

  it "turns the note into cards and queues verification and embedding" do
    allow(Wikitech::ExtractEntries).to receive(:call).and_return(Result.ok([ godot ]))

    expect { described_class.perform_now(note_id: note.id) }
      .to have_enqueued_job(Wikitech::VerifyRepoJob).and have_enqueued_job(Wikitech::EmbedEntryJob)

    expect(note.reload).to be_status_processed
    expect(note.processed_at).to be_present
    expect(note.entries.map(&:name)).to eq([ "Godot" ])
  end

  it "does not verify again a repository already checked" do
    create(:wikitech_entry, organization: note.organization, name: "Godot", repo_url: godot.repo_url, repo_checked_at: 1.day.ago)
    allow(Wikitech::ExtractEntries).to receive(:call).and_return(Result.ok([ godot ]))

    expect { described_class.perform_now(note_id: note.id) }.not_to have_enqueued_job(Wikitech::VerifyRepoJob)
  end

  it "discards a note with nothing technical" do
    allow(Wikitech::ExtractEntries).to receive(:call).and_return(Result.ok([]))

    described_class.perform_now(note_id: note.id)

    expect(note.reload).to be_status_discarded
  end

  it "skips notes already processed and missing ones" do
    note.update!(status: :processed)
    allow(Wikitech::ExtractEntries).to receive(:call)

    described_class.perform_now(note_id: note.id)
    described_class.perform_now(note_id: SecureRandom.uuid)

    expect(Wikitech::ExtractEntries).not_to have_received(:call)
  end

  it "leaves the note pending when the AI switch is off" do
    Settings::Global.instance.update!(ai_wikitech_enabled: false)
    allow(Wikitech::ExtractEntries).to receive(:call)

    described_class.perform_now(note_id: note.id)

    expect(Wikitech::ExtractEntries).not_to have_received(:call)
    expect(note.reload).to be_status_pending
  end

  it "retries a temporary AI failure" do
    allow(Wikitech::ExtractEntries).to receive(:call)
      .and_return(Result.err(Ai::Llm::Client::Unavailable.new("down", code: "R503-LLM-001", status: :service_unavailable).to_app_error))

    expect { described_class.perform_now(note_id: note.id) }.to have_enqueued_job(described_class)
  end

  it "records the failure on the note when the retries are over" do
    allow(Wikitech::ExtractEntries).to receive(:call)
      .and_return(Result.err(Ai::Llm::Client::Unavailable.new("down", code: "R503-LLM-001", status: :service_unavailable).to_app_error))
    job = described_class.new(note_id: note.id)
    # retry_on counts attempts per exception filter, not by `executions`.
    job.exception_executions = { [ TransientFailure ].to_s => ApplicationJob::MAX_ATTEMPTS - 1 }

    job.perform_now

    expect(note.reload).to have_attributes(status: "pending", last_error: "R503-LLM-001")
  end

  # CYRA-1281 — the AI service down is one failure, told once by Ai::CheckLlmHealthJob; a truncated
  # answer is this note's own problem and stays in the error list even in the middle of an outage.
  describe "after the retries" do
    def last_attempt(error)
      allow(Wikitech::ExtractEntries).to receive(:call).and_return(Result.err(error))
      described_class.new(note_id: note.id).tap do |job|
        job.exception_executions = { [ TransientFailure ].to_s => ApplicationJob::MAX_ATTEMPTS - 1 }
      end
    end

    before { allow(CloseYourIt).to receive(:capture_exception) }

    it "the outage is shared and hourly recovery does not duplicate the retained note" do
      last_attempt(Ai::Llm::Client::Unavailable.new("down", code: "R503-LLM-001", status: :service_unavailable).to_app_error).perform_now

      expect(Ai::Outage.where.not(reported_at: nil).count).to eq(1)
      expect(note.reload).to have_attributes(status: "pending", last_error: "R503-LLM-001")

      note.update_columns(created_at: 2.hours.ago)
      expect { Wikitech::ProcessPendingNotesJob.perform_now }
        .not_to have_enqueued_job(described_class).with(note_id: note.id)
    end

    it "a truncated answer keeps its reason on the note and is still reported" do
      truncated = AppError.new("AI response exceeded the length limit", code: "R502-LLM-006")

      last_attempt(truncated).perform_now

      expect(note.reload).to have_attributes(status: "pending", last_error: "R502-LLM-006")
      expect(CloseYourIt).to have_received(:capture_exception).with(truncated, handled: false)
    end
  end

  # CYRA-1281 — the same cases through the real path: Ai::Llm::Client on the wire, Ai::Structured,
  # Wikitech::ExtractEntries turning the client error into a result, and every attempt of the job run
  # as the queue would. What the client says on a cut answer (`finish_reason: "length"` → R502-LLM-006)
  # is decided there, not here: these examples prove the job never mistakes it for the service down.
  describe "through the AI client, attempt after attempt" do
    include ActiveJob::TestHelper

    let(:url) { "https://llm.test/v1/chat/completions" }
    let(:client) { Ai::Llm::Client.new(api_key: "test-key", base_url: "https://llm.test/v1", model: "test-model") }
    let(:other) { create(:wikitech_note, body: "Zig is a language for robust software.") }

    def sse(text, finish)
      [ { "id" => "c1", "choices" => [ { "delta" => { "content" => text }, "finish_reason" => finish } ] }, :done ]
        .map { |event| event == :done ? "data: [DONE]\n\n" : "data: #{event.to_json}\n\n" }.join
    end

    let(:down) { { status: 503, body: "{}" } }
    let(:truncated) { { status: 200, body: sse("{\"items\":[{\"name\":\"Go", "length") } }
    let(:nothing_technical) { { status: 200, body: sse({ items: [] }.to_json, "stop") } }

    # The queue engine by hand: only this job's runs, retries included; follow-ups stay queued.
    def drain
      while (job = enqueued_jobs.find { |queued| queued["job_class"] == described_class.name })
        enqueued_jobs.delete(job)
        ActiveJob::Base.execute(job)
      end
    end

    # What reached CloseYourIt, by code: the error list a person reads.
    let(:reported_codes) { [] }

    before do
      client
      allow(Ai::Llm::Client).to receive(:new).and_return(client)
      allow(CloseYourIt).to receive(:capture_exception) { |error, **| reported_codes << error.try(:code) }
    end

    it "prolonged outage: every note waits its attempts and none becomes an error" do
      request = stub_request(:post, url).to_return(down)

      [ note, other ].each { |pending| described_class.perform_later(note_id: pending.id) }
      drain

      expect(request).to have_been_requested.times(2 * ApplicationJob::MAX_ATTEMPTS)
      expect(reported_codes.compact).to be_empty
      expect([ note.reload, other.reload ].map(&:last_error)).to all(eq("R503-LLM-001"))
      expect([ note, other ]).to all(be_status_pending)
    end

    it "an answer too long is retried as before, then reported, and its reason stays on the note" do
      request = stub_request(:post, url).to_return(truncated)

      described_class.perform_later(note_id: note.id)
      drain

      expect(request).to have_been_requested.times(ApplicationJob::MAX_ATTEMPTS)
      expect(reported_codes.compact).to eq([ "R502-LLM-006" ])
      expect(note.reload).to have_attributes(status: "pending", last_error: "R502-LLM-006")
    end

    it "during an outage, the note whose answer is too long is still reported, the others are not" do
      stub_request(:post, url).to_return(down)
      stub_request(:post, url).with { |req| req.body.include?("Zig is a language") }.to_return(truncated)

      [ note, other ].each { |pending| described_class.perform_later(note_id: pending.id) }
      drain

      expect(reported_codes.compact).to eq([ "R502-LLM-006" ])
      expect(note.reload.last_error).to eq("R503-LLM-001")
      expect(other.reload.last_error).to eq("R502-LLM-006")
    end

    # The attempts are one budget for the whole TransientFailure family: an outage that spent the
    # first ones does not hide the cut answer that arrives on the last.
    it "a cut answer on the last attempt, after the outage, is still reported" do
      stub_request(:post, url).to_return(down, down, truncated)

      described_class.perform_later(note_id: note.id)
      drain

      expect(reported_codes.compact).to eq([ "R502-LLM-006" ])
    end

    it "resumes the original payload when the service returns" do
      stub_request(:post, url).to_return(down, down, down, nothing_technical)
      described_class.perform_later(note_id: note.id)
      drain
      expect(note.reload).to be_status_pending

      note.update_columns(created_at: 2.hours.ago)
      travel 1.hour do
        Ai::ResumeDeferredWorkJob.perform_now
        perform_enqueued_jobs(only: Ai::ExecuteDeferredWorkJob)
      end
      drain

      expect(note.reload).to have_attributes(status: "discarded", last_error: nil)
      expect(reported_codes.compact).to be_empty
    end
  end
end
