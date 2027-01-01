# frozen_string_literal: true

module Alerting
  module Rules
    # Installs an organization's DEFAULT alert rules. Without a rule an uptime or server event opens the
    # incident on the panel but warns NOBODY: Alerting::Evaluate finds no rule and delivers nothing
    # (CYRA-207, CYRA-242). The rules are org-wide (project/environment nil), so they cover every monitor.
    # Idempotent: an ORG-WIDE rule already there for that event, even one switched off by hand, is not
    # created again. Called by the provisioning (Provision/seed) and by the backfill of existing organizations.
    class InstallDefaults < ApplicationService
      # name = label canonico dell'event_type (member.alerting.event_types.*), coerente coi default
      # inglesi di Types::InstallDefaults. L'utente può rinominarle/disattivarle dalla pagina Avvisi.
      # Le soglie storiche restano opt-in. CYRA-515 installa invece tre guardrail prudenti espliciti
      # (slot DB 80%, volume 85%, inode 80%): senza una regola questi segnali verrebbero raccolti ma
      # scartati da Evaluate. Ogni default a soglia porta quindi il proprio valore.
      DEFAULTS = [
        { event_type: :uptime_down,           name: "Sito non raggiungibile" },
        { event_type: :uptime_up,             name: "Sito di nuovo raggiungibile" },
        { event_type: :uptime_slow,           name: "Uptime slow" },
        # CYRA-477: senza questo default un job schedulato che si ferma non avvisa nessuno (l'evento
        # "Cron mancato" esisteva nella tendina ma nessuna regola lo usava). Project-scoped come gli
        # uptime → org-wide copre tutti i cron. Copre le org NUOVE; le esistenti restano volutamente
        # scoperte finché non attivano la regola dal banner di copertura (index cron, Scenario 1) — il
        # backfill di massa nasconderebbe quel banner. Attivandola, i cron già fermi ricevono subito
        # l'avviso (Crons::AlertActiveMissed).
        { event_type: :cron_missed,           name: "Cron missed" },
        # CYRA-1257: il gemello per il lavoro che parte e finisce male. Come cron_missed copre solo le
        # org NUOVE, senza backfill. throttle a 1h: un lavoro orario che oscilla fra riuscito e fallito
        # entrerebbe in errore a ogni giro, e l'avviso si ripete al massimo una volta l'ora.
        { event_type: :cron_failed,           name: "Cron failed", throttle_seconds: 3600 },
        { event_type: :server_down,           name: "Macchina non raggiungibile" },
        { event_type: :server_up,             name: "Macchina ripristinata" },
        { event_type: :server_service_failed, name: "Servizio in errore" },
        { event_type: :server_smart_failing,  name: "Disco in errore" },
        { event_type: :server_container_down, name: "Contenitore caduto" },
        # CYAG-25: a port exposed beyond the machine stopped listening.
        { event_type: :server_port_gone,      name: "Porta sparita" },
        # CYRA-1460: the nightly updates found a problem and stopped.
        { event_type: :server_nightly_updates_stopped, name: "Aggiornamenti notturni fermati" },
        # CYRA-512: gemello di "Macchina ripristinata". Senza una regola default l'avviso di rientro non
        # partirebbe mai e la caduta resterebbe l'ultima parola sul feed, anche a guasto chiuso.
        { event_type: :server_container_up,   name: "Contenitori tornati su" },
        { event_type: :server_db_down,        name: "Database non raggiungibile" },
        { event_type: :server_db_connection_usage, name: "Connessioni database alte", threshold: 80 },
        { event_type: :server_data_volume_disk, name: "Spazio dati quasi pieno", threshold: 85 },
        { event_type: :server_inode, name: "Inode quasi esauriti", threshold: 80 },
        # CYRA-676: due segnali già raccolti che non avvisavano nessuno. Gli aggiornamenti di
        # sicurezza erano in UI e azionabili ma senza event_type; il silenzio (macchina che risponde
        # con dati fermi) era documentato come pericoloso nel modello e restava muto.
        { event_type: :server_security_updates, name: "Aggiornamenti di sicurezza in attesa" },
        { event_type: :server_silent,           name: "Dati fermi" },
        # CYRA-775: without this rule the refusal would only be in the logs, and choosing NOT to declare
        # those machines down would look like a system that stays silent. Throttle of 1h (not the default
        # 5'): the check runs every minute and a long episode would repeat the alert twenty-five times.
        { event_type: :server_ingest_rejected,  name: "Dati delle macchine respinti", throttle_seconds: 3600 },
        # CYRA-679: predittivo, il valore è la stima in giorni (non una soglia percentuale).
        { event_type: :server_disk_forecast,    name: "Spazio dati in esaurimento" },
        { event_type: :server_replication_down, name: "Replica scollegata" },
        { event_type: :server_replication_up, name: "Replica ripristinata" },
        { event_type: :server_container_restart_loop, name: "Contenitore che si riavvia in continuazione" },
        { event_type: :server_container_stable, name: "Contenitore di nuovo stabile" },
        # CYAG-22: Kubernetes clusters watched by closeyourit-kube.
        { event_type: :cluster_down,               name: "Cluster muto" },
        { event_type: :cluster_up,                 name: "Cluster di nuovo raggiungibile" },
        { event_type: :cluster_node_not_ready,     name: "Macchina del cluster non pronta" },
        { event_type: :cluster_node_pressure,      name: "Macchina del cluster sotto sforzo" },
        { event_type: :cluster_workload_crashloop, name: "App che riparte di continuo" },
        { event_type: :cluster_workload_degraded,  name: "App a metà" },
        # CYRA-147: statistiche, idee, attività — senza una regola default nessuno riceverebbe
        # questi avvisi appena creata l'org. Il PICCO di traffico (analytics_traffic_spike) resta opt-in:
        # spesso è benigno (campagna, bot), lo attiva chi lo vuole. Tutti senza soglia.
        { event_type: :analytics_traffic_drop,     name: "Traffic drop" },
        { event_type: :idea_created,               name: "New idea" },
        { event_type: :idea_commented,             name: "New idea comment" },
        { event_type: :workload_due_soon,          name: "Task due soon" },
        # CYRA-506: una vulnerabilità nuova senza regola non avviserebbe nessuno. Il filtro di
        # gravità NON sta qui ma su min_level della regola, che l'utente alza se vuole solo le
        # critiche; il ticket automatico invece parte solo da high in su, sempre.
        { event_type: :vulnerability_new,          name: "New vulnerability" },
        { event_type: :runtime_eol,                name: "Runtime end of life" },
        # CYRA-1144: senza una regola la vulnerabilità ignorata tornerebbe aperta in silenzio, e la
        # scadenza scelta da chi l'aveva ignorata non arriverebbe a nessuno.
        { event_type: :vulnerability_ignore_expired, name: "Ignored vulnerability expired" },
        # CYRA-528: senza una regola il rilievo SEO grave verrebbe scritto e poi nessuno lo saprebbe
        # finché non apre la pagina — cioè, di solito, dopo che il traffico è già sceso.
        { event_type: :seo_issue_new,              name: "Nuovo rilievo SEO" }
      ].freeze

      def initialize(organization:, created_by: nil)
        @organization = organization
        @created_by = created_by
      end

      def call
        # UNA query per tutti i default, non una per ciascuno: `exists?` dentro il ciclo faceva scattare
        # Prosopite sul percorso di registrazione (N+1 su `alerting_rules`). Oggetti (non `pluck`) perché
        # il cast dell'enum restituisce le chiavi come stringhe, mentre `pluck` darebbe gli interi grezzi.
        rules = Alerting::Rule
                .where(organization_id: @organization.id, event_type: DEFAULTS.map { |d| d[:event_type] })
                .select(:event_type, :project_id, :environment_id)
                .to_a

        # "Già installata" dipende da come Alerting::Evaluate seleziona le regole per quel tipo di evento:
        # - eventi PROJECT-SCOPED (uptime_*): solo una regola ORG-WIDE (project/environment nil) copre
        #   tutti i monitor; una scoped su un progetto/ambiente lascia gli altri scoperti → non conta come
        #   installata e la org-wide va comunque creata.
        # - eventi ORG-SCOPED (server_*): Evaluate#matching_org_rules IGNORA project/environment,
        #   quindi QUALSIASI regola per quell'evento (anche scoped, anche disabilitata a mano) copre già
        #   tutta l'org. Crearne una org-wide sarebbe un doppione (Evaluate consegnerebbe due volte, il
        #   dedup_key non distingue le regole) o riaccenderebbe un avviso spento di proposito.
        any_scope = rules.map(&:event_type).to_set
        org_wide = rules.select { |r| r.project_id.nil? && r.environment_id.nil? }.map(&:event_type).to_set

        DEFAULTS.each do |default|
          event_type = default[:event_type].to_s
          installed = Alerting::Rule.org_scoped_event?(event_type) ? any_scope : org_wide
          next if installed.include?(event_type)

          Alerting::Rule.create!(
            organization: @organization, created_by: @created_by,
            event_type: default[:event_type], name: default[:name], enabled: true,
            # Explicit throttle only where it is needed (cron_failed = 1h); otherwise the model's default (5').
            **default.slice(:threshold, :throttle_seconds)
          )
        end
        Result.ok(@organization)
      end
    end
  end
end
