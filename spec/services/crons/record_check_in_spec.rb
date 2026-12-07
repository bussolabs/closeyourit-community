# frozen_string_literal: true

require "rails_helper"

RSpec.describe Crons::RecordCheckIn, type: :service do
  let(:project) { create(:project) }

  it "primo check-in crea il monitor (zero config) con default e stato ok" do
    result = described_class.call(project:, slug: "nightly", name: "Nightly", expected_interval_minutes: 30)

    expect(result).to be_ok
    monitor = project.cron_monitors.sole
    expect(monitor.slug).to eq("nightly")
    expect(monitor.name).to eq("Nightly")
    expect(monitor.expected_interval_minutes).to eq(30)
    expect(monitor).to be_status_ok
    expect(monitor.check_ins.count).to eq(1)
  end

  it "check-in successivo aggiorna last_check_in_at, riazzera missed_alerted_at e resta ok" do
    described_class.call(project:, slug: "nightly")
    monitor = project.cron_monitors.sole
    monitor.update!(status: :missed, missed_alerted_at: Time.current)

    described_class.call(project:, slug: "nightly")

    expect(monitor.reload).to be_status_ok
    expect(monitor.missed_alerted_at).to be_nil
    expect(monitor.check_ins.count).to eq(2)
  end

  it "un check-in arrivato fuori ordine resta nello storico ma non regredisce snapshot e configurazione" do
    newer_at = Time.utc(2026, 7, 13, 20, 2)
    older_at = newer_at - 1.minute
    described_class.call(
      project:, slug: "nightly", expected_interval_minutes: 2, grace_minutes: 1, at: newer_at
    )

    described_class.call(
      project:, slug: "nightly", expected_interval_minutes: 60, grace_minutes: 5, at: older_at
    )

    monitor = project.cron_monitors.sole
    expect(monitor.reload).to have_attributes(
      last_check_in_at: newer_at, expected_interval_minutes: 2, grace_minutes: 1
    )
    expect(monitor.check_ins.order(:checked_in_at).pluck(:checked_in_at)).to eq([ older_at, newer_at ])
  end

  it "configurazione invalida su monitor esistente resta un Result.err senza check-in parziale" do
    described_class.call(project:, slug: "nightly", expected_interval_minutes: 2)
    monitor = project.cron_monitors.sole

    expect do
      @result = described_class.call(project:, slug: "nightly", expected_interval_minutes: 0)
    end.not_to change(monitor.check_ins, :count)

    expect(@result).to be_err
    expect(@result.error.code).to eq("R422-CRON-001")
    expect(monitor.reload.expected_interval_minutes).to eq(2)
  end

  it "status fail viene registrato sul check-in" do
    described_class.call(project:, slug: "nightly", status: "fail", duration_ms: 1200)
    check_in = project.cron_monitors.sole.check_ins.sole
    expect(check_in).to be_status_fail
    expect(check_in.duration_ms).to eq(1200)
  end

  it "slug blank → Result.err R422-CRON-001" do
    result = described_class.call(project:, slug: "")
    expect(result).to be_err
    expect(result.error.code).to eq("R422-CRON-001")
  end

  it "environment per code viene risolto e legato al monitor" do
    env = create(:environment, organization: project.organization, code: "production")
    described_class.call(project:, slug: "nightly", environment: "production")
    expect(project.cron_monitors.sole.environment).to eq(env)
  end
  # CYRA-696 — lo stato del monitor scriveva `ok` a ogni check-in senza guardare com'era andato: un
  # lavoro che parte puntuale e fallisce ogni volta restava verde, e l'unico evento cron esistente
  # (quello mancato) copre il caso opposto.
  describe "lo stato del monitor segue l'esito del check-in (CYRA-696)" do
    it "un check-in fallito non lascia il monitor verde" do
      described_class.call(project:, slug: "nightly")
      expect(project.cron_monitors.sole).to be_status_ok

      described_class.call(project:, slug: "nightly", status: "fail", reason: "disco pieno")

      expect(project.cron_monitors.sole).to be_status_failing
    end

    it "il primo check-in fallito nasce già rosso, non verde" do
      described_class.call(project:, slug: "nightly", status: "fail")
      expect(project.cron_monitors.sole).to be_status_failing
    end

    it "un check-in riuscito dopo un fallimento riporta il monitor verde" do
      described_class.call(project:, slug: "nightly", status: "fail")
      described_class.call(project:, slug: "nightly")

      expect(project.cron_monitors.sole).to be_status_ok
    end

    it "un fallito arrivato fuori ordine non sporca lo stato corrente" do
      newer_at = Time.utc(2026, 7, 13, 20, 2)
      described_class.call(project:, slug: "nightly", at: newer_at)

      described_class.call(project:, slug: "nightly", status: "fail", at: newer_at - 1.minute)

      monitor = project.cron_monitors.sole
      expect(monitor).to be_status_ok
      expect(monitor.check_ins.count).to eq(2)
    end
  end

  # CYRA-1257 — un fallimento colorava solo il pannello: ora il lavoro che ENTRA in errore avvisa, con la
  # stessa coda e lo stesso subject di cron_missed.
  describe "l'avviso del lavoro fallito (CYRA-1257)" do
    include ActiveJob::TestHelper

    def cron_failed_jobs
      enqueued_jobs.count do |job|
        job["job_class"] == "Alerting::EvaluateJob" && job["arguments"].first["event_type"] == "cron_failed"
      end
    end

    it "un lavoro riuscito che fallisce accoda l'avviso cron_failed sul suo monitor" do
      described_class.call(project:, slug: "nightly")
      monitor = project.cron_monitors.sole

      expect { described_class.call(project:, slug: "nightly", status: "fail", reason: "disco pieno") }
        .to have_enqueued_job(Alerting::EvaluateJob)
        .with(hash_including(event_type: "cron_failed", subject_type: "Crons::Monitor", subject_id: monitor.id,
                             project_id: project.id))
    end

    it "un lavoro già in errore non ripete l'avviso a ogni check-in fallito" do
      described_class.call(project:, slug: "nightly")
      described_class.call(project:, slug: "nightly", status: "fail")
      described_class.call(project:, slug: "nightly", status: "fail")

      expect(cron_failed_jobs).to eq(1)
    end

    it "un lavoro che torna a fallire dopo un successo avvisa di nuovo" do
      described_class.call(project:, slug: "nightly", status: "fail")
      described_class.call(project:, slug: "nightly")
      described_class.call(project:, slug: "nightly", status: "fail")

      expect(cron_failed_jobs).to eq(2)
    end

    it "il primo check-in fallito avvisa: un lavoro mai riuscito non resta muto" do
      described_class.call(project:, slug: "nightly", status: "fail")

      expect(cron_failed_jobs).to eq(1)
    end

    it "un check-in riuscito non avvisa" do
      described_class.call(project:, slug: "nightly")

      expect(cron_failed_jobs).to eq(0)
    end

    it "un fallito arrivato fuori ordine non avvisa" do
      newer_at = Time.utc(2026, 7, 13, 20, 2)
      described_class.call(project:, slug: "nightly", at: newer_at)
      described_class.call(project:, slug: "nightly", status: "fail", at: newer_at - 1.minute)

      expect(cron_failed_jobs).to eq(0)
    end

    it "un lavoro spento non avvisa" do
      described_class.call(project:, slug: "nightly")
      project.cron_monitors.sole.update!(enabled: false)
      described_class.call(project:, slug: "nightly", status: "fail")

      expect(cron_failed_jobs).to eq(0)
    end

    it "il battito ridotto di un automator bloccato segna il fallimento senza avvisare" do
      described_class.call(project:, slug: "automator-minion-1")
      described_class.call(project:, slug: "automator-minion-1", status: "fail", alert_on_fail: false)

      expect(project.cron_monitors.sole).to be_status_failing
      expect(cron_failed_jobs).to eq(0)
    end

    # AC-1, AC-3: il segnale di fallimento del backup diventa una notifica, con il motivo nel testo.
    it "con la regola di default il fallimento arriva come notifica a chi vede il progetto" do
      organization = project.organization
      owner = create(:account).tap { |account| create(:membership, account:, organization:, role: :owner) }
      Alerting::Rules::InstallDefaults.call(organization:)
      described_class.call(project:, slug: "db-backup", name: "Backup DB produzione")

      perform_enqueued_jobs(only: Alerting::EvaluateJob) do
        described_class.call(project:, slug: "db-backup", status: "fail", reason: "pg_dump: connessione rifiutata")
      end

      notification = Alerting::Notification.where(account: owner, via: :in_app, event_type: :cron_failed).sole
      expect(notification.title).to include("Backup DB produzione")
      expect(notification.body).to include("pg_dump: connessione rifiutata")
    end
  end
end
