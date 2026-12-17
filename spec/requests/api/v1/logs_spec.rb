# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Logs (ingest bearer)", type: :request do
  include ActiveJob::TestHelper

  describe "stable identifiers across job retries" do
    [ :single, :batch ].each do |shape|
      it "replays the serialized #{shape} job after a post-write failure without duplicates" do
        base = log.except("event_id")
        body = if shape == :single
          base
        else
          [ base, base.deep_dup, base.merge("event_id" => nil),
            base.merge("event_id" => ""), base.merge("event_id" => "   "),
            base.merge("event_id" => "\u0000"), base.merge("event_id" => " " * 255 + "x"),
            base.merge("event_id" => "provided"), { "message" => "" }, 42 ]
        end
        post "/api/v1/projects/#{project.id}/logs", params: body.to_json, headers: headers
        expect(response).to have_http_status(:accepted)
        expected = shape == :single ? 1 : 8
        expect(response.parsed_body.dig("data", "accepted")).to eq(expected)
        queued = enqueued_jobs.find { |entry| entry[:job] == Logs::IngestJob }.deep_dup
        args = ActiveJob::Arguments.deserialize(queued.fetch(:args)).first
        ids = args.fetch(:payload).first(expected).map { |item| item.fetch("event_id") }
        expect(ids.uniq.size).to eq(expected)
        expect(ids).to all(be_present)
        expect(ids.last).to eq("provided") if shape == :batch
        expect(ids.first).to match(/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/)

        allow(Logs::Ingest::Record).to receive(:call).and_wrap_original do |original, **kwargs|
          original.call(**kwargs)
          raise "failure after write"
        end
        expect { Logs::IngestJob.perform_now(**args) }.to raise_error("failure after write")
        expect(project.logs_entries.count).to eq(expected)
        allow(Logs::Ingest::Record).to receive(:call).and_call_original
        retry_args = ActiveJob::Arguments.deserialize(queued.fetch(:args)).first
        Logs::IngestJob.perform_now(**retry_args)
        expect(project.logs_entries.pluck(:event_id)).to match_array(ids)
      end
    end
  end

  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:environment) { create(:environment, organization:).tap { |e| project.environments << e } }
  let(:secret) do
    Projects::Tokens::Issue.call(
      project:, name: "CI", host: "bugs.example.com", environment:
    ).value[:secret]
  end
  let(:headers) { { "Authorization" => "Bearer #{secret}", "CONTENT_TYPE" => "application/json" } }

  def log(over = {})
    { "event_id" => SecureRandom.uuid, "level" => "info", "message" => "hello",
      "timestamp" => Time.current.iso8601 }.merge(over)
  end

  it_behaves_like "private ingest boundary", "logs", Logs::IngestJob, Logs::Ingest::Record, :call do
    let(:privacy_payload) do
      log("message" => "#{privacy_marker} #{privacy_email} token=#{privacy_token}",
          "attributes" => { "nested" => [ privacy_email, { "password" => privacy_token } ] },
          "unused" => privacy_email)
    end
  end

  it "bearer valido + array → 202 { data: { accepted } } e un solo IngestJob batch" do
    body = [ log, log, log ]
    expect do
      post "/api/v1/projects/#{project.id}/logs", params: body.to_json, headers: headers
    end.to have_enqueued_job(Logs::IngestJob).once

    expect(response).to have_http_status(:accepted)
    expect(response.parsed_body.dig("data", "accepted")).to eq(3)
  end

  it "accetta anche un singolo oggetto" do
    expect do
      post "/api/v1/projects/#{project.id}/logs", params: log.to_json, headers: headers
    end.to have_enqueued_job(Logs::IngestJob).once

    expect(response.parsed_body.dig("data", "accepted")).to eq(1)
  end

  it "end-to-end: il job crea le voci di log" do
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/logs", params: [ log, log ].to_json, headers: headers
    end
    expect(project.logs_entries.count).to eq(2)
  end

  it "persists scrubbed messages and deduplicates a replayed delivery" do
    body = log("message" => "User private-1210@example.test signed in", "trace_id" => "request-1210")
    2.times do
      perform_enqueued_jobs do
        post "/api/v1/projects/#{project.id}/logs", params: body.to_json, headers: headers
      end
    end
    expect(project.logs_entries.count).to eq(1)
    expect(project.logs_entries.sole.message).to eq("User [FILTERED] signed in")
    expect(project.logs_entries.sole.trace_id).to eq("request-1210")
  end

  # CYRA-214 / Scenario 2: la sanitizzazione PII è server-side (gira nel job d'ingest, non nel client),
  # quindi vale per QUALSIASI mittente — anche un POST grezzo da riga di comando senza alcun SDK. Qui
  # l'email arriva in chiaro nel payload e viene persistita come [FILTERED], indipendente dal mittente.
  it "ingest grezzo senza SDK: i dati personali negli attributes sono nascosti a valle (Scenario 2)" do
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/logs",
           params: log("attributes" => { "email" => "raw@sender.com", "area" => "signup" }).to_json,
           headers: headers
    end
    entry = project.logs_entries.last
    expect(entry.data["email"]).to eq("[FILTERED]")
    expect(entry.data["area"]).to eq("signup")
  end

  it "senza bearer → 401" do
    post "/api/v1/projects/#{project.id}/logs", params: [ log ].to_json,
         headers: { "CONTENT_TYPE" => "application/json" }
    expect(response).to have_http_status(:unauthorized)
  end

  it "BOLA: project_id del path ≠ progetto del token → 404 con envelope" do
    other = create(:project, organization:)
    post "/api/v1/projects/#{other.id}/logs", params: [ log ].to_json, headers: headers
    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body.dig("error", "code")).to eq("R404-LOG-001")
  end

  it "batch oltre il limite → 413 R413-LOG-002" do
    body = Array.new(Logs::Constants::MAX_BATCH + 1) { log }
    post "/api/v1/projects/#{project.id}/logs", params: body.to_json, headers: headers
    expect(response).to have_http_status(:content_too_large)
    expect(response.parsed_body.dig("error", "code")).to eq("R413-LOG-002")
  end

  it "body malformato → 422 R422-LOG-001" do
    post "/api/v1/projects/#{project.id}/logs", params: "{nope", headers: headers
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.dig("error", "code")).to eq("R422-LOG-001")
  end

  describe "B4: batch interamente non valido" do
    it "tutti i message vuoti/blank → 422 R422-LOG-004, nessun IngestJob" do
      body = [ log("message" => ""), log("message" => "   ") ]
      expect do
        post "/api/v1/projects/#{project.id}/logs", params: body.to_json, headers: headers
      end.not_to have_enqueued_job(Logs::IngestJob)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "code")).to eq("R422-LOG-004")
    end

    it "batch misto (1 valido + 1 vuoto) → 202 { accepted: 1 } e accoda il job" do
      body = [ log, log("message" => "") ]
      expect do
        post "/api/v1/projects/#{project.id}/logs", params: body.to_json, headers: headers
      end.to have_enqueued_job(Logs::IngestJob).once

      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body.dig("data", "accepted")).to eq(1)
    end

    it "singolo valido → 202 { accepted: 1 }" do
      post "/api/v1/projects/#{project.id}/logs", params: log.to_json, headers: headers
      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body.dig("data", "accepted")).to eq(1)
    end
  end

  describe "authenticated gateway redelivery (CYRA-1258)" do
    let(:gateway_secret) { "gateway-shared-secret" }
    let(:timestamp) { Time.current.iso8601 }
    let(:gateway_headers) do
      headers.merge("X-CloseYourIt-Request-Id" => "gw-req-1", "X-CloseYourIt-Gateway-Secret" => gateway_secret)
    end

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("INGEST_GATEWAY_SECRET").and_return(gateway_secret)
    end

    def anonymous_logs
      %w[uno due tre].map { |message| log("message" => message, "timestamp" => timestamp).except("event_id") }
    end

    def deliver(body, with_headers)
      perform_enqueued_jobs do
        post "/api/v1/projects/#{project.id}/logs", params: body.to_json, headers: with_headers
      end
      expect(response).to have_http_status(:accepted)
    end

    it "keeps three entries when a batch is replayed" do
      deliver(anonymous_logs, gateway_headers)
      expect(project.logs_entries.count).to eq(3)
      ids = project.logs_entries.pluck(:event_id)
      expect(ids).to all(match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/))

      deliver(anonymous_logs, gateway_headers)

      expect(project.logs_entries.count).to eq(3)
      expect(project.logs_entries.pluck(:event_id)).to match_array(ids)
    end

    it "does not discard independent public logs" do
      deliver(anonymous_logs, gateway_headers.except("X-CloseYourIt-Gateway-Secret"))
      deliver(anonymous_logs, gateway_headers.merge("X-CloseYourIt-Gateway-Secret" => "wrong"))

      expect(project.logs_entries.count).to eq(6)
    end

    it "respects client identifiers across log batches" do
      client_id = SecureRandom.uuid
      deliver([ log("event_id" => client_id) ], gateway_headers.merge("X-CloseYourIt-Request-Id" => "gw-a"))
      deliver([ log("event_id" => client_id) ], gateway_headers.merge("X-CloseYourIt-Request-Id" => "gw-b"))

      expect(project.logs_entries.pluck(:event_id)).to eq([ client_id ])
    end
  end

  # Privacy scrubbing now precedes serialization; full normalization still runs only in the job.
  describe "CYRA-58: pre-check leggero (niente doppia Normalize)" do
    it "conta gli accettabili senza invocare Normalize completa nel thread web" do
      body = [ log("attributes" => { "deep" => { "token" => "s", "nested" => { "k" => "v" } } }), log, log ]
      expect(Logs::Ingest::Normalize).not_to receive(:call)

      expect do
        post "/api/v1/projects/#{project.id}/logs", params: body.to_json, headers: headers
      end.to have_enqueued_job(Logs::IngestJob).once

      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body.dig("data", "accepted")).to eq(3)
    end

    it "il conteggio resta esatto anche con item da scartare (message blank)" do
      body = [ log, log("message" => ""), log("message" => "   ") ]
      expect(Logs::Ingest::Normalize).not_to receive(:call)

      post "/api/v1/projects/#{project.id}/logs", params: body.to_json, headers: headers
      expect(response.parsed_body.dig("data", "accepted")).to eq(1)
    end
  end
end
