# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Metrics (ingest bearer)", type: :request do
  include ActiveJob::TestHelper

  describe "stable identifiers across job retries" do
    [ :single, :batch ].each do |shape|
      it "replays the serialized #{shape} job after a post-write failure without duplicates" do
        base = sample.except("sample_id")
        body = if shape == :single
          base
        else
          [ base, base.deep_dup, base.merge("sample_id" => nil),
            base.merge("sample_id" => ""), base.merge("sample_id" => "   "),
            base.merge("sample_id" => "provided"), { "kind" => "bogus" }, 42 ]
        end
        post "/api/v1/projects/#{project.id}/metrics", params: body.to_json, headers: headers
        expect(response).to have_http_status(:accepted)
        expected = shape == :single ? 1 : 6
        expect(response.parsed_body.dig("data", "accepted")).to eq(shape == :single ? 1 : 8)
        queued = enqueued_jobs.find { |entry| entry[:job] == Metrics::IngestJob }.deep_dup
        args = ActiveJob::Arguments.deserialize(queued.fetch(:args)).first
        ids = args.fetch(:payload).first(expected).map { |item| item.fetch("sample_id") }
        expect(ids.uniq.size).to eq(expected)
        expect(ids).to all(be_present)
        expect(ids.last).to eq("provided") if shape == :batch
        expect(ids.first).to match(/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/)

        allow(Metrics::Ingest::Record).to receive(:call_batch).and_wrap_original do |original, **kwargs|
          original.call(**kwargs)
          raise "failure after write"
        end
        expect { Metrics::IngestJob.perform_now(**args) }.to raise_error("failure after write")
        expect(project.metric_samples.count).to eq(expected)
        group = project.metric_groups.sole
        expect(group.samples_count).to eq(expected)
        expect(group.duration_total_ms).to eq(expected * 120.0)
        aggregates = group.attributes.slice("samples_count", "duration_total_ms", "duration_min_ms", "duration_max_ms")
        allow(Metrics::Ingest::Record).to receive(:call_batch).and_call_original
        retry_args = ActiveJob::Arguments.deserialize(queued.fetch(:args)).first
        Metrics::IngestJob.perform_now(**retry_args)
        expect(project.metric_samples.pluck(:sample_id)).to match_array(ids)
        expect(group.reload.attributes.slice(*aggregates.keys)).to eq(aggregates)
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

  def sample(over = {})
    {
      "kind" => "slow_query", "sample_id" => SecureRandom.uuid, "duration_ms" => 120.0,
      "sql" => "SELECT 1", "occurred_at" => Time.current.iso8601
    }.merge(over)
  end

  it_behaves_like "private ingest boundary", "metrics", Metrics::IngestJob, Metrics::Ingest::Record, :call_batch do
    let(:privacy_payload) do
      sample("sql" => "SELECT * FROM users WHERE email = '#{privacy_email}' AND token = '#{privacy_token}'",
             "context" => { "note" => privacy_marker, "nested" => [ privacy_email, privacy_token ] })
    end
  end

  it "persists typed secrets only as placeholders after a serialized batch is replayed" do
    key = "ghp_#{'0' * 32}FAKE"
    body = [ sample("sql" => "SELECT 1 /* #{key} */", "context" => { "nested" => [ key ] }) ]
    post "/api/v1/projects/#{project.id}/metrics", params: body.to_json, headers: headers
    expect(response).to have_http_status(:accepted)
    queued = enqueued_jobs.find { |item| item[:job] == Metrics::IngestJob }
    expect(queued.to_json).not_to include(key, "0" * 32)
    expect(queued.to_json).to include("[FILTERED:github_token]")
    Metrics::IngestJob.deserialize(queued.deep_dup).perform_now
    # Only the deliberate replay repeats the entire job outside the first scan.
    allow_n_plus_one { Metrics::IngestJob.deserialize(queued.deep_dup).perform_now }
    expect(project.metric_samples.count).to eq(1)
    expect(project.metric_samples.sole.payload.to_json).not_to include(key, "0" * 32)
    expect(project.metric_samples.sole.payload.to_json).to include("[FILTERED:github_token]")
  end

  it "keeps grouping, duplicates and trace links after queue scrubbing" do
    first = sample("sql" => "SELECT * FROM users WHERE email = 'first-1210@example.test'", "trace_id" => "trace-1210")
    second = sample("sql" => "SELECT * FROM users WHERE email = 'second-1210@example.test'", "trace_id" => "trace-1210")
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/metrics", params: [ first, second, first ].to_json, headers: headers
    end

    expect(response.parsed_body.dig("data", "accepted")).to eq(3)
    expect(project.metric_samples.count).to eq(2)
    expect(project.metric_groups.sole.samples_count).to eq(2)
    expect(project.metric_samples.pluck(:trace_id)).to eq([ "trace-1210", "trace-1210" ])
    expect(project.metric_samples.pluck(:payload).to_json).not_to include("first-1210@example.test", "second-1210@example.test")
  end

  it "bearer valido + array → 202 { data: { accepted } } e accoda UN SOLO IngestJob per richiesta (CYRA-43)" do
    body = [ sample("sample_id" => "a"), sample("sample_id" => "b") ]
    expect do
      post "/api/v1/projects/#{project.id}/metrics", params: body.to_json, headers: headers
    end.to have_enqueued_job(Metrics::IngestJob).once

    expect(response).to have_http_status(:accepted)
    expect(response.parsed_body.dig("data", "accepted")).to eq(2)
  end

  it "end-to-end: il singolo job batcha l'intero array (group + N sample)" do
    body = [ sample("sample_id" => "a"), sample("sample_id" => "b"), sample("sample_id" => "c") ]
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/metrics", params: body.to_json, headers: headers
    end
    expect(project.metric_groups.count).to eq(1)
    expect(project.metric_groups.sole.samples_count).to eq(3)
    expect(project.metric_samples.count).to eq(3)
  end

  it "accetta anche un singolo oggetto" do
    expect do
      post "/api/v1/projects/#{project.id}/metrics", params: sample.to_json, headers: headers
    end.to have_enqueued_job(Metrics::IngestJob).once

    expect(response.parsed_body.dig("data", "accepted")).to eq(1)
  end

  it "end-to-end: il job crea group + sample" do
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/metrics", params: [ sample ].to_json, headers: headers
    end
    expect(project.metric_groups.count).to eq(1)
    expect(project.metric_samples.count).to eq(1)
  end

  describe "authenticated gateway redelivery (CYRA-1258)" do
    let(:gateway_secret) { "gateway-shared-secret" }
    let(:gateway_headers) do
      headers.merge("X-CloseYourIt-Request-Id" => "gw-req-1", "X-CloseYourIt-Gateway-Secret" => gateway_secret)
    end
    let(:body) { [ sample.except("sample_id"), sample.except("sample_id") ] }

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("INGEST_GATEWAY_SECRET").and_return(gateway_secret)
    end

    def deliver(with_headers)
      perform_enqueued_jobs do
        post "/api/v1/projects/#{project.id}/metrics", params: body.to_json, headers: with_headers
      end
      expect(response).to have_http_status(:accepted)
    end

    it "does not add samples or increment metrics on replay" do
      2.times { deliver(gateway_headers) }

      expect(project.metric_samples.count).to eq(2)
      expect(project.metric_groups.sole.samples_count).to eq(2)
    end

    it "keeps independent public samples" do
      deliver(gateway_headers.except("X-CloseYourIt-Gateway-Secret"))
      deliver(gateway_headers.merge("X-CloseYourIt-Gateway-Secret" => "wrong"))

      expect(project.metric_samples.count).to eq(4)
    end
  end

  it "senza bearer → 401" do
    post "/api/v1/projects/#{project.id}/metrics", params: [ sample ].to_json,
         headers: { "CONTENT_TYPE" => "application/json" }
    expect(response).to have_http_status(:unauthorized)
  end

  it "BOLA: project_id del path ≠ progetto del token → 404" do
    other = create(:project, organization:)
    post "/api/v1/projects/#{other.id}/metrics", params: [ sample ].to_json, headers: headers
    expect(response).to have_http_status(:not_found)
  end

  it "body malformato → 422 R422-METRIC-001" do
    post "/api/v1/projects/#{project.id}/metrics", params: "{nope", headers: headers
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.dig("error", "code")).to eq("R422-METRIC-001")
  end

  it "end-to-end: un verdetto performance_issue (n_plus_one) crea group + sample con trace_id" do
    perf = {
      "kind" => "performance_issue", "subtype" => "n_plus_one", "sample_id" => SecureRandom.uuid,
      "duration_ms" => 320.0, "occurred_at" => Time.current.iso8601, "trace_id" => "req-xyz",
      "sql" => "SELECT * FROM orders WHERE user_id = 7", "source" => "app/models/user.rb:10", "query_count" => 50
    }
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/metrics", params: [ perf ].to_json, headers: headers
    end
    expect(response).to have_http_status(:accepted)
    group = project.metric_groups.first
    expect(group.kind).to eq("performance_issue")
    expect(group.subtype).to eq("n_plus_one")
    expect(project.metric_samples.first.trace_id).to eq("req-xyz")
  end

  # CYRA-194: ParamsWrapper wrappava il body JSON sotto la chiave singolare del controller (`metric`)
  # e faceva merge! in request.request_parameters — cioè proprio ciò che l'ingest persiste. Ogni
  # campione inviato SINGOLARMENTE portava così una copia integrale di sé stesso, mai letta da
  # nessuno: ~51% del payload in produzione. Il batch ne era immune (la copia cade fuori da `_json`).
  it "ingest singolo: il payload salvato non contiene una copia di sé stesso (CYRA-194)" do
    perform_enqueued_jobs do
      post "/api/v1/projects/#{project.id}/metrics", params: sample.to_json, headers: headers
    end

    payload = project.metric_samples.sole.payload
    expect(payload).not_to have_key("metric")
    expect(payload["sql"]).to eq("SELECT <n>") # templatizzato da Normalize, come sempre
  end

  it "batch oltre il cap → 413 R413-METRIC-004 senza accodare nulla" do
    body = Array.new(Metrics::Constants::MAX_BATCH + 1) { sample }
    expect do
      post "/api/v1/projects/#{project.id}/metrics", params: body.to_json, headers: headers
    end.not_to have_enqueued_job(Metrics::IngestJob)
    expect(response).to have_http_status(:content_too_large)
    expect(response.parsed_body.dig("error", "code")).to eq("R413-METRIC-004")
  end

  # CYRA-112: cap byte del batch, distinto dal cap sul NUMERO di campioni (R413-METRIC-004): un
  # batch sotto le 1000 righe ma con payload sproporzionalmente enorme sfuggiva a ogni limite.
  # Il confine si testa variando il limite a body fisso, così content_length è esattamente noto:
  # X-1 (sotto → accettato), X (uguale → accettato, il gate è `>`), X+1 (sopra → rifiutato).
  describe "cap byte del batch (CYRA-112)" do
    let(:body) { [ sample ].to_json }

    it "sotto il limite (X-1) → 202" do
      stub_const("Metrics::Constants::MAX_BYTES", body.bytesize + 1)
      post "/api/v1/projects/#{project.id}/metrics", params: body, headers: headers
      expect(response).to have_http_status(:accepted)
    end

    it "esattamente al limite (X) → 202" do
      stub_const("Metrics::Constants::MAX_BYTES", body.bytesize)
      post "/api/v1/projects/#{project.id}/metrics", params: body, headers: headers
      expect(response).to have_http_status(:accepted)
    end

    it "oltre il limite (X+1) → 413 R413-METRIC-006 senza accodare nulla" do
      stub_const("Metrics::Constants::MAX_BYTES", body.bytesize - 1)
      expect do
        post "/api/v1/projects/#{project.id}/metrics", params: body, headers: headers
      end.not_to have_enqueued_job(Metrics::IngestJob)
      expect(response).to have_http_status(:content_too_large)
      expect(response.parsed_body.dig("error", "code")).to eq("R413-METRIC-006")
    end

    # Il cap deve precedere auth E parse: senza bearer né X-Sentry-Auth l'autenticazione ingest legge
    # params[:sentry_key], e con ciò parserebbe il body. Un payload enorme e malformato deve dare 413
    # (limite di risorse in testa alla catena), non 422 (parse fallito) né 401 (auth fallita).
    it "oltre il limite, senza credenziale e malformato → 413 (precede auth e parse)" do
      stub_const("Metrics::Constants::MAX_BYTES", 10)
      post "/api/v1/projects/#{project.id}/metrics",
           params: "[ malformato e ben oltre i dieci byte", headers: { "CONTENT_TYPE" => "application/json" }
      expect(response).to have_http_status(:content_too_large)
      expect(response.parsed_body.dig("error", "code")).to eq("R413-METRIC-006")
    end
  end
end
