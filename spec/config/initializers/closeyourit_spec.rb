require "rails_helper"

RSpec.describe "CloseYourIt initializer" do
  subject(:configuration) { CloseYourIt.configuration }

  it "uses the conservative self-monitoring profile" do
    expect(configuration).to have_attributes(
      slow_query_threshold_ms: 250,
      capture_handled_errors: true,
      report_active_job_errors: true,
      capture_rails_logs: true,
      capture_rails_logs_min_level: :warn,
      detect_performance_issues: false,
      send_pii: false,
      capture_request_body: false,
      capture_query_bindings: false,
      capture_method_arguments: false
    )
  end

  it "drops slow-query events that touch the internal telemetry tables" do
    internal_payloads = [
      { "kind" => "slow_query", "sql" => "INSERT INTO \"errors_events\" (\"id\") VALUES (?)" },
      { "kind" => "slow_query", "sql" => "UPDATE \"errors_groups\" SET \"count\" = ? WHERE \"id\" = ?" },
      { "kind" => "slow_query", "sql" => "INSERT INTO \"metrics_samples\" (\"id\") VALUES (?)" },
      { "kind" => "slow_query", "sql" => "SELECT * FROM \"errors_events\" WHERE \"project_id\" = ? AND \"event_id\" = ?" },
      { "kind" => "slow_query", "sql" => "INSERT INTO \"logs_entries\" (\"id\") VALUES (?)" }
    ]

    internal_payloads.each do |payload|
      expect(configuration.before_send.call(payload)).to be_nil
    end
  end

  it "keeps slow-query events for product tables" do
    payload = { "kind" => "slow_query", "sql" => "SELECT * FROM \"members\" WHERE \"id\" = ?" }

    expect(configuration.before_send.call(payload)).to eq(payload)
  end

  it "keeps non slow-query events untouched" do
    payload = { "kind" => "error", "message" => "boom" }

    expect(configuration.before_send.call(payload)).to eq(payload)
  end

  # CYRA-849 — anello di retroazione del 2026-09-16. La corsia `ingest` va sopra il minuto di attesa, la
  # gemma emette un `job_queue_latency` per OGNI job servito, e quella misura si spedisce come un
  # nuovo Metrics::IngestJob sulla STESSA corsia: guadagno 1:1, la coda non rientra mai da sola
  # (16.000 arretrati, 16 minuti di ritardo sui dati dei server, allarmi «dati fermi» falsi su tutta
  # la flotta). Stessa forma del loop Solid Cable già chiuso da `excluded_exceptions`.
  it "scarta le metriche dei job della corsia di ricezione dati" do
    [ "job_queue_latency", "slow_job" ].each do |subtype|
      payload = {
        "kind" => "performance_issue", "subtype" => subtype,
        "label" => "Metrics::IngestJob", "queue" => "ingest", "duration_ms" => 1_120_015.33
      }

      expect(configuration.before_send.call(payload)).to be_nil
    end
  end

  it "tiene le metriche dei job di ogni altra corsia" do
    payload = {
      "kind" => "performance_issue", "subtype" => "job_queue_latency",
      "label" => "Uptime::CheckJob", "queue" => "uptime", "duration_ms" => 61_000.0
    }

    expect(configuration.before_send.call(payload)).to eq(payload)
  end

  # Gli altri performance_issue (n_plus_one, slow_request, high_query_count) non portano `queue`:
  # la guardia non deve mangiarseli.
  it "tiene i rilievi di performance che non riguardano un job" do
    payload = { "kind" => "performance_issue", "subtype" => "n_plus_one", "label" => "TicketsController#index" }

    expect(configuration.before_send.call(payload)).to eq(payload)
  end

  describe "PostgreSQL shutdown during Solid Queue shutdown" do
    let(:message) { "connection to server failed: FATAL:  the database system is shutting down\n" }
    let(:supervisor) { SolidQueue::ForkSupervisor.new(SolidQueue::Configuration.new) }
    let(:refusal) { error_payload(PG::ConnectionBad.new(message)) }

    after { SolidQueueShutdown.reset! }

    def error_payload(error, cause: nil)
      exception = cause ? wrapped(error, cause) : error
      CloseYourIt::ErrorEvent.from_exception(exception, configuration: configuration).to_h
    end

    def wrapped(error, cause)
      raise error, cause: cause
    rescue StandardError => raised
      raised
    end

    it "drops only the explicit refusal after the supervisor receives stop" do
      expect(configuration.before_send.call(refusal)).to equal(refusal)
      supervisor.stop
      expect(configuration.before_send.call(refusal)).to be_nil
      SolidQueue::ForkSupervisor.new(SolidQueue::Configuration.new).send(:run_start_hooks)
      expect(configuration.before_send.call(refusal)).to equal(refusal)
    end

    it "sends the refusal only while the worker is active, even before shutdown callbacks run" do
      transport = instance_spy(CloseYourIt::Transport)
      allow(CloseYourIt::Transport).to receive(:new).and_return(transport)
      client = CloseYourIt::Client.new(configuration.dup.tap { |config| config.async_threads = 0 })
      event = CloseYourIt::ErrorEvent.from_exception(PG::ConnectionBad.new(message), configuration: configuration)
      worker = SolidQueue::Worker.new
      worker.send(:run_start_hooks)

      client.capture_event(event)
      expect(transport).to have_received(:send_event).once
      worker.stop
      client.capture_event(event)
      expect(transport).to have_received(:send_event).once
    end

    it "recognizes a refusal reported only by the original cause" do
      payload = error_payload(ActiveRecord::ConnectionNotEstablished.new("wrapped"), cause: PG::ConnectionBad.new(message))
      expect(configuration.before_send.call(payload)).to equal(payload)
      supervisor.stop
      expect(configuration.before_send.call(payload)).to be_nil
    end

    it "does not inherit shutdown in another process" do
      supervisor.stop
      allow(Process).to receive(:pid).and_return(Process.pid + 1)
      expect(configuration.before_send.call(refusal)).to equal(refusal)
    end

    it "keeps unrelated failures and malformed events during shutdown" do
      supervisor.stop
      others = [
        error_payload(RuntimeError.new(message)),
        error_payload(ActiveRecord::ConnectionNotEstablished.new("Connection refused"),
                      cause: PG::ConnectionBad.new("Connection refused")),
        error_payload(PG::ConnectionBad.new("password authentication failed")),
        error_payload(PG::CannotConnectNow.new("the database system is starting up")),
        error_payload(PG::AdminShutdown.new("terminating connection due to administrator command")),
        error_payload(ActiveRecord::ConnectionTimeoutError.new("pool exhausted")),
        { "kind" => "error", "exception" => "not a hash" }
      ]

      others.each { |payload| expect(configuration.before_send.call(payload)).to equal(payload) }
    end

    [ SolidQueue::Worker, SolidQueue::Dispatcher, SolidQueue::Scheduler ].each do |role|
      it "keeps unexpected #{role} exits visible" do
        process = role.new(recurring_tasks: [])
        process.send(:run_start_hooks)
        process.send(:run_stop_hooks)
        expect(configuration.before_send.call(refusal)).to equal(refusal)
      end

      it "recognizes #{role} stop immediately and resets on a new start" do
        process = role.new(recurring_tasks: [])
        process.send(:run_start_hooks)
        process.stop
        expect(configuration.before_send.call(refusal)).to be_nil
        process.send(:run_callbacks, :shutdown) do
          expect(configuration.before_send.call(refusal)).to be_nil
        end
        role.new(recurring_tasks: []).send(:run_start_hooks)
        expect(configuration.before_send.call(refusal)).to equal(refusal)
      end
    end
  end

  it "does not raise slow_query_threshold_ms to hide the noise" do
    expect(configuration.slow_query_threshold_ms).to eq(250)
  end

  it "is disabled when the ingest token is missing" do
    candidate = CloseYourIt::Configuration.new
    candidate.endpoint_url = "https://ingest.example.com"
    candidate.project_id = "e3e38dc6-eef3-4bb6-b95c-5af54c2936b3"
    candidate.environment = "production"
    candidate.token = nil

    expect(candidate).not_to be_enabled
  end
end
