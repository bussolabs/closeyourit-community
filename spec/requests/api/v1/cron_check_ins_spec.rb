# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::CronCheckIns (ingest bearer)", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:, key: "CYRA") }
  let(:environment) { create(:environment, organization:).tap { |e| project.environments << e } }
  let(:token) do
    Projects::Tokens::Issue.call(project:, name: "CI", host: "bugs.example.com", environment:).value[:secret]
  end
  let(:headers) { { "Authorization" => "Bearer #{token}" } }

  it "check-in crea il monitor al primo ping → 202" do
    expect do
      post "/api/v1/projects/#{project.id}/crons/nightly/check_in", headers:,
           params: { name: "Nightly digest", expected_interval_minutes: 30 }
    end.to change(project.cron_monitors, :count).by(1)

    expect(response).to have_http_status(:accepted)
    expect(response.parsed_body.dig("data", "slug")).to eq("nightly")
  end

  it "answers with the slug and the state of the monitor, nothing else" do
    post "/api/v1/projects/#{project.id}/crons/nightly/check_in", headers:, params: { name: "Nightly digest" }

    expect(response.parsed_body).to eq("data" => { "slug" => "nightly", "status" => "ok" })
  end

  it "check-in ripetuto non duplica il monitor" do
    post "/api/v1/projects/#{project.id}/crons/nightly/check_in", headers: headers
    expect do
      post "/api/v1/projects/#{project.id}/crons/nightly/check_in", headers:, params: { status: "fail" }
    end.not_to change(project.cron_monitors, :count)
    expect(project.cron_monitors.sole.check_ins.count).to eq(2)
  end

  # CYRA-484 — il motivo del fallimento in parole: senza, «fallito» costringeva ad andare a cercarlo
  # nei log dell'applicazione. Facoltativo: un programma che non lo manda continua a funzionare.
  describe "motivo del fallimento" do
    it "arriva col check-in e resta sulla riga" do
      post "/api/v1/projects/#{project.id}/crons/nightly/check_in", headers:,
           params: { status: "fail", reason: "Connessione al database rifiutata" }

      expect(response).to have_http_status(:accepted)
      expect(project.cron_monitors.sole.check_ins.sole.reason).to eq("Connessione al database rifiutata")
    end

    it "senza motivo il check-in funziona come prima" do
      post "/api/v1/projects/#{project.id}/crons/nightly/check_in", headers:, params: { status: "fail" }

      expect(response).to have_http_status(:accepted)
      expect(project.cron_monitors.sole.check_ins.sole.reason).to be_nil
    end

    # Un messaggio lunghissimo non deve far fallire il check-in: si taglia.
    it "un motivo troppo lungo viene tagliato, non rifiutato" do
      post "/api/v1/projects/#{project.id}/crons/nightly/check_in", headers:,
           params: { status: "fail", reason: "x" * 900 }

      expect(response).to have_http_status(:accepted)
      expect(project.cron_monitors.sole.check_ins.sole.reason.length).to eq(Crons::CheckIn::REASON_MAX_CHARS)
    end
  end

  it "senza token → 401" do
    post "/api/v1/projects/#{project.id}/crons/nightly/check_in"
    expect(response).to have_http_status(:unauthorized)
  end

  it "token di un ALTRO progetto → 404 (anti-BOLA)" do
    other = create(:project, organization:)
    post "/api/v1/projects/#{other.id}/crons/nightly/check_in", headers: headers
    expect(response).to have_http_status(:not_found)
  end

  it "refuses a token without the ingest scope" do
    read_only = Projects::Tokens::Issue.call(project:, name: "Read", host: "bugs.example.com", environment:,
                                             scopes: [ "read" ]).value[:secret]

    expect do
      post "/api/v1/projects/#{project.id}/crons/nightly/check_in", headers: { "Authorization" => "Bearer #{read_only}" }
    end.not_to change(project.cron_monitors, :count)

    expect(response).to have_http_status(:forbidden)
    expect(response.parsed_body.dig("error", "code")).to eq("R403-AUTH-002")
  end

  # CYRA-1512 — the machines sent their own state with the check-in: those fields count for nothing now.
  it "ignores the fields of a machine heartbeat: the check-in lands and a failure still alerts" do
    expect do
      post "/api/v1/projects/#{project.id}/crons/nightly/check_in", headers:, as: :json,
           params: { status: "fail", host_id: SecureRandom.uuid, host_status: "busy", slots: 2, hang: { state: "stuck" } }
    end.to have_enqueued_job(Alerting::EvaluateJob).with(hash_including(event_type: "cron_failed"))

    expect(response).to have_http_status(:accepted)
    expect(project.cron_monitors.sole).to be_status_failing
  end
end
