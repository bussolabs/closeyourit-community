# frozen_string_literal: true

module Ticketing
  # Trasforma un Ticketing::Event (+ jsonb `data`) in una frase leggibile localizzata e in
  # un'icona per la timeline. Tutto il branching per-action vive qui (testabile in isolamento),
  # non nel partial. Le label nel `data` sono già snapshot umane (vedi RecordActivity).
  class ActivityPresenter
    ICONS = {
      "created" => "circle-plus",
      "updated" => "pen",
      "status_changed" => "refresh-cw",
      "assigned" => "user-check",
      "unassigned" => "user-x",
      "reviewer_changed" => "user-pen",
      "reporter_changed" => "user-round-pen",
      "milestone_changed" => "flag",
      "moved_to_project" => "folder-input",
      "comment_deleted" => "message-circle-off",
      "attached" => "paperclip",
      "attachment_removed" => "unlink",
      "review_rejected" => "rotate-ccw",
      "review_approved" => "circle-check",
      "linked" => "link",
      "branch_created" => "git-branch",
      "pull_request_opened" => "git-pull-request",
      "pull_request_merged" => "git-merge",
      "pull_request_closed" => "git-pull-request",
      # CYRA-609 — l'unione del codice ha provato a chiudere il ticket e la lavorazione ha detto no.
      # Il tentativo resta scritto: senza, una chiusura rifiutata sarebbe indistinguibile da una mai
      # tentata, e chi guarda si chiederebbe perché il ticket è ancora aperto.
      "pull_request_autoclose_declined" => "git-merge",
      # CYRA-1154 — main moved and the delivered proposal no longer merges: the work went back to the agent.
      "pull_request_conflict" => "git-pull-request",
      # Gate di eleggibilità agenti (CYRA-184): robot = verdetto del modello, scudo = decisione umana.
      "agent_eligibility_evaluated" => "bot",
      "agent_eligibility_overridden" => "shield-half",
      # Chi doveva approvare ha chiesto precisazioni invece di decidere (CYRA-262).
      "clarification_requested" => "circle-question-mark",
      # Fotografia immutabile della guidance consegnata alla presa in carico (CYRA-76).
      "work_context_captured" => "camera",
      # Prerequisiti tra ticket (CYRA-82): grafo per l'aggiunta, scollegamento per la rimozione.
      "dependency_added" => "workflow",
      "dependency_removed" => "unlink",
      # La lavorazione automatica si è fermata davanti a un prerequisito aperto (CYRA-597).
      "dependency_blocked" => "hand",
      # Il lavoro era già fatto nel codice e il ticket si è chiuso da sé (CYRA-675).
      "already_done" => "check-check",
      # Domande e risposte di primo livello (CYRA-779). La chiusura è la domanda RITIRATA: chi
      # ha chiesto non ha più bisogno di sapere, e senza una riga sua resterebbe indistinguibile
      # da una domanda a cui nessuno ha mai risposto.
      "question_asked" => "circle-question-mark",
      "question_answered" => "reply",
      "question_closed" => "circle-x",
      # La consegna è andata avanti da sola perché i controlli erano tutti verdi (CYRA-868).
      "autopilot_auto_approved" => "fast-forward",
      # The council's plan approved itself (CYRA-1133).
      "plan_council_approved" => "users",
      # A machine's work paused, resumed or stopped by a person (CYRA-1134).
      "agent_work_paused" => "pause",
      "agent_work_resumed" => "play",
      "agent_work_stopped" => "square",
      # The work is finished and whoever follows the ticket is told (CYRA-1137).
      "work_finished" => "rocket",
      # The supporter approved a low-risk plan (CYRA-1193).
      "plan_supporter_approved" => "life-buoy",
      # Issue sync with GitHub: born there, published there, link broken, and the changes that did
      # not land on one side — overtaken, refused, unknown person, text kept here (CYRA-1055).
      "github_issue_imported" => "github",
      "github_issue_published" => "github",
      "github_issue_unlinked" => "unlink",
      "github_change_superseded" => "git-compare",
      "github_change_declined" => "hand",
      "github_assignee_unknown" => "user-x",
      "github_text_kept" => "scissors",
      "github_reconciled" => "refresh-cw",
      # The supporter's approval wrote the plan's proposed acceptance items into the ticket (CYRA-1334).
      "plan_supporter_added_items" => "list-plus",
      # An acceptance item changed after the plan was approved: planning again (CYRA-1319).
      "plan_reopened_items_changed" => "rotate-ccw",
      # The supporter sent stopped work back to the agent, or stopped an agent for safety (CYRA-1197).
      "workflow_supporter_retried" => "rotate-ccw",
      "agent_launch_confirmed" => "bot",
      "agent_safety_stopped" => "shield-alert",
      # The attempts ran out: over once on another engine, set aside the second time (CYRA-1327).
      "workflow_restarted_other_engine" => "repeat",
      "workflow_set_aside" => "archive",
      # Allowed again after a set-aside: the work starts over from triage (CYRA-1364).
      "workflow_resumed" => "rotate-cw",
      "workflow_resumed_automatically" => "rotate-cw",
      # A person pressed retry on a stopped run.
      "workflow_unblocked" => "rotate-cw",
      "review_rework_recovered" => "rotate-cw",
      # The check on the files a delivery really changed (CYRA-1291).
      "delivery_scope_stopped" => "file-warning",
      "delivery_scope_would_stop" => "flask-conical",
      "delivery_scope_outside_plan" => "file-diff",
      "delivery_scope_tests_removed" => "flask-conical-off",
      # The check on the proofs a delivery declares (CYRA-1292).
      "delivery_evidence_stopped" => "clipboard-x",
      "delivery_evidence_would_stop" => "clipboard-list",
      "delivery_checks_stopped" => "shield-x",
      "delivery_checks_would_stop" => "shield-question",
      # The check on who re-read a delivery (CYRA-1297).
      "delivery_review_stopped" => "user-x",
      "delivery_review_would_stop" => "user-search",
      # The check on what the Tester ran (CYAU-329).
      "delivery_tester_stopped" => "test-tube-diagonal",
      "delivery_tester_would_stop" => "test-tubes",
      "delivery_tester_ran" => "test-tube",
      "delivery_tester_release_passed" => "monitor-check",
      "delivery_tester_release_missing" => "monitor-x",
      # The fast lane for small low-risk plans (CYRA-1300).
      "plan_fast_lane_approved" => "zap",
      "plan_fast_lane_would_approve" => "flask-conical",
      "delivery_fast_lane_stopped" => "zap-off",
      "plan_skipped" => "zap",
      "delivery_sensitive_stopped" => "shield-alert",
      # A person sent a release cancelled after staging back to its closers (CYRA-1285).
      "release_resumed" => "play",
      # A new production error in the 30 minutes after the release (CYRA-1196).
      "release_watch_error_found" => "bug"
    }.freeze

    # Ordine canonico dei campi nella frase `updated`: il jsonb NON preserva l'insertion order,
    # quindi senza questo l'elenco ("titolo, stato") apparirebbe in ordine arbitrario dopo il
    # round-trip in DB. I campi non previsti finiscono in coda (default index).
    FIELD_ORDER = %w[
      title kind description weight scenarios conditions technical_analysis status priority assignee milestone platforms
    ].freeze

    # Transizioni di stato che, quando le compie un'automazione, ottengono una frase dedicata
    # (CYRA-385): non "Tizio ha cambiato lo stato" ma "L'automazione ha portato il ticket in …".
    AUTOMATED_STATUS_ACTIONS = %w[status_changed review_approved review_rejected].freeze

    # `visible_ticket_ids` (CYRA-789): i ticket che CHI LEGGE può vedere fra quelli nominati dalle
    # righe `linked` — un collegamento cross-project è legittimo, conoscerne il codice no. nil = non
    # si sa chi sta leggendo (append realtime: lo stream è UNO per ticket, condiviso da tutti i
    # lettori, quindi la frase non può essere personalizzata) → si tace il codice. Il default è
    # prudente: al ricaricamento della pagina chi ha i permessi lo rilegge per intero.
    def initialize(event, visible_ticket_ids: nil)
      @event = event
      @visible_ticket_ids = visible_ticket_ids
    end

    # CYRA-1219 — the automatic go-ahead, its withdrawal and the rollout's reopening never look like a person's choice.
    GO_AHEAD_ICONS = { "automatic" => "badge-check", "withdrawn" => "shield-off", "rollout_reopened" => "rotate-ccw" }.freeze

    def icon
      go_ahead = @event.data["go_ahead"] if @event.action == "agent_eligibility_overridden"
      GO_AHEAD_ICONS[go_ahead] || ICONS.fetch(@event.action, "info")
    end

    # L'attore reale è un'automazione (agente/host) quando è un service account. È il segnale che
    # riscrive le frasi di transizione e accende il badge dedicato nel partial, senza inventare nulla:
    # o l'attore registrato è un service account, o non lo è.
    def automated?
      @event.actor&.service? || false
    end

    def sentence
      return automated_status_sentence if automated? && AUTOMATED_STATUS_ACTIONS.include?(@event.action)
      return updated_sentence if @event.action == "updated"
      return reviewer_sentence if @event.action == "reviewer_changed"
      return linked_sentence if @event.action == "linked"
      return reporter_sentence if @event.action == "reporter_changed"
      return moved_sentence if @event.action == "moved_to_project"
      return release_watch_sentence if @event.action == "release_watch_error_found"
      return created_on_behalf_sentence if @event.action == "created" && @event.data["on_behalf_of"].present?
      return agent_eligibility_sentence if @event.action.start_with?("agent_eligibility_")
      return work_steering_sentence if @event.action.start_with?("agent_work_")
      return github_sentence if @event.action.start_with?("github_")
      return delivery_gate_sentence if @event.action.start_with?("delivery_scope_", "delivery_evidence_", "delivery_checks_", "delivery_review_", "delivery_tester_",
                                                             "delivery_fast_lane_", "plan_fast_lane_", "delivery_sensitive_")

      I18n.t("member.tickets.activity.#{@event.action}", **interpolations)
    end

    # Nome dell'attore, snapshot-first (resiste alla cancellazione dell'account). Pubblico:
    # riusato dal blocco Audit (vedi TicketsHelper#audit_actor_name) oltre che internamente.
    def actor_name
      @event.actor_name.presence ||
        @event.actor&.name.presence ||
        I18n.t("member.tickets.activity.unknown_actor")
    end

    # CYRA-406 — dietro questa riga c'era un programma, non una persona: o un account di servizio,
    # o un sistema che si è dichiarato per nome senza avere un account (rietichettatura automatica,
    # webhook GitHub). Serve al riquadro di audit per non mostrarlo con le iniziali di una persona.
    def machine? = automated? || (@event.actor_id.nil? && @event.actor_name.present?)

    private

    # Frase impersonale per un cambio di stato compiuto da un'automazione (CYRA-385). Menziona SOLO la
    # destinazione (`to`, label snapshottata e già umana): chi legge vuole sapere dov'è finito il
    # ticket. Il nome dell'attore reale (il service account) vive nel badge accanto, non nella frase —
    # così la riga NON è attribuita a una persona e resta chiara anche senza leggere il nome.
    def automated_status_sentence
      I18n.t("member.tickets.activity.automated.#{@event.action}", to: dig("status", "to"))
    end

    # CYRA-1352 — both codes are snapshots: the old one names the project the ticket left.
    def moved_sentence
      I18n.t("member.tickets.activity.moved_to_project", actor: actor_name, from: @event.data["from"], to: @event.data["to"])
    end

    # CYRA-1196 — the new production error seen in the 30 minutes after the release, with its version.
    def release_watch_sentence
      I18n.t("member.tickets.activity.release_watch_error_found",
             version: @event.data["version"].presence || "—", error: @event.data["error"])
    end

    # `updated` aggrega più campi: compone la lista dei campi cambiati (label i18n) dal jsonb.
    # Fallback generico se il diff non porta nomi di campo (difensivo: UpdateTicket#log_changes
    # non emette `updated` con diff vuoto).
    def updated_sentence
      # Tie-break secondario sulla chiave: due campi NON in FIELD_ORDER avrebbero lo stesso rank
      # (size) e sort_by (non stabile) li ordinerebbe in modo arbitrario → la chiave stessa li
      # rende deterministici. Oggi tutte le chiavi sono in FIELD_ORDER, è hardening difensivo.
      keys = @event.data.keys.sort_by { |key| [ FIELD_ORDER.index(key) || FIELD_ORDER.size, key ] }
      fields = keys.map { |key| I18n.t("member.tickets.activity.field.#{key}", default: key.to_s) }
      return I18n.t("member.tickets.activity.updated_generic", actor: actor_name) if fields.empty?

      I18n.t("member.tickets.activity.updated", actor: actor_name, fields: fields.join(", "))
    end

    # Eleggibilità agenti (CYRA-184): il `to` nel jsonb è il valore dell'enum ("allowed"), non una
    # frase — va tradotto, altrimenti la timeline mostrerebbe l'identificatore tecnico a un utente
    # non tecnico. L'evento automatico non ha attore (l'ha deciso il modello), quello di override sì.
    #
    # Due chiavi possibili perché sono due campi diversi (CYRA-770): il giro automatico racconta il
    # PARERE, quello umano la DECISIONE. La vecchia chiave resta letta per seconda — gli eventi
    # scritti prima della separazione sono nel database e devono continuare a leggersi.
    def agent_eligibility_sentence
      return go_ahead_sentence if @event.data["go_ahead"].present?

      to = (dig("agent_eligibility_advice", "to") || dig("agent_eligibility", "to")).to_s
      value = I18n.t("member.tickets.activity.agent_eligibility_value.#{to}", default: to)
      I18n.t("member.tickets.activity.#{@event.action}", actor: actor_name, to: value)
    end

    # CYRA-1219 — the automatic go-ahead says so, and on which advice; taking it back says why the ticket waits
    # again. Events written before it carry no `go_ahead` and keep the sentence above.
    def go_ahead_sentence
      case @event.data["go_ahead"]
      when "withdrawn"
        key = @event.data["withdrawn_because"] == "content_changed" ? "_on_change" : ""
        return I18n.t("member.tickets.activity.agent_eligibility_go_ahead_withdrawn#{key}", actor: actor_name)
      when "rollout_reopened" then return I18n.t("member.tickets.activity.agent_eligibility_rollout_reopened", actor: actor_name)
      end

      reason = @event.data["advice_reason"].to_s.strip.truncate(240)
      return I18n.t("member.tickets.activity.agent_eligibility_auto_go_ahead", actor: actor_name) if reason.empty?

      I18n.t("member.tickets.activity.agent_eligibility_auto_go_ahead_with_reason", actor: actor_name, reason:)
    end

    # CYRA-789 — il collegamento fra ticket attraversa i progetti di proposito (il gate duplicati lo
    # crea verso il ticket che ha suggerito questo), quindi la riga può nominare un ticket che chi
    # legge non ha diritto di conoscere: il codice porta con sé la chiave del progetto e l'esistenza
    # del ticket. Esce solo a chi quel ticket lo vede davvero; altrimenti resta il fatto (qualcuno ha
    # collegato qualcosa, e di che tipo di legame si tratta).
    #
    # Il permesso si decide sull'ID scritto nell'evento, MAI sul codice: la chiave di progetto è
    # un'etichetta rinominabile, e può essere riassegnata a un altro progetto — un confronto fra
    # stringhe farebbe cambiare padrone al permesso insieme al nome. Gli eventi scritti prima di
    # CYRA-789 non portano l'id e restano senza codice: meno leggibili, mai indiscreti.
    def linked_sentence
      kind = I18n.t("member.tickets.links.kind.#{@event.data['kind']}", default: @event.data["kind"].to_s)
      return I18n.t("member.tickets.activity.linked_hidden", actor: actor_name, kind: kind) unless linked_ticket_visible?

      I18n.t("member.tickets.activity.linked", actor: actor_name, ticket: @event.data["ticket"].to_s, kind: kind)
    end

    def linked_ticket_visible?
      id = @event.data["ticket_id"]
      id.present? && @visible_ticket_ids.present? && @visible_ticket_ids.include?(id)
    end

    # reviewer_changed è un'unica action con data {from, to}: to nil = revisore rimosso. Due chiavi
    # (impostato/rimosso) come per l'assegnazione, ma senza sdoppiare l'action nell'allow-list.
    def reviewer_sentence
      to = dig("reviewer", "to")
      key = to.present? ? "reviewer_changed" : "reviewer_removed"
      I18n.t("member.tickets.activity.#{key}", actor: actor_name, to: to)
    end

    # CYRA-1086 — a ticket opened for the project's client names who it was opened for.
    def created_on_behalf_sentence
      I18n.t("member.tickets.activity.created_on_behalf", actor: actor_name, reporter: @event.data["on_behalf_of"])
    end

    def reporter_sentence
      I18n.t("member.tickets.activity.reporter_changed", actor: actor_name, to: dig("reporter", "to"))
    end

    # Solo i placeholder usati dalla chiave dell'action (gli extra verrebbero comunque ignorati
    # da I18n, ma teniamo l'hash minimo e leggibile).
    def interpolations
      base = { actor: actor_name }
      case @event.action
      # La reason del reject NON è interpolata nella frase: il testo vive nel commento creato
      # dallo stesso rifiuto (niente dato doppio in timeline); nel data resta solo per audit/CLI.
      when "status_changed", "review_rejected", "review_approved"
        base.merge(from: dig("status", "from"), to: dig("status", "to"))
      when "assigned"
        base.merge(to: dig("assignee", "to"))
      when "attached"
        # Separatore " · " (non virgola): un filename può contenere virgole → ambiguità.
        base.merge(filenames: Array(@event.data["filenames"]).join(" · "))
      when "attachment_removed"
        base.merge(filename: @event.data["filename"])
      when "comment_deleted"
        base.merge(author: @event.data["author_name"])
      # CYRA-597 — la lavorazione automatica si è fermata davanti a un prerequisito aperto. La frase
      # dice quanti sono e quali: senza i codici, chi legge sa che si è fermato ma non cosa aspettare.
      when "dependency_blocked"
        codes = Array(@event.data["dependencies"]).filter_map { |d| d["code"] }
        base.merge(count: @event.data["open_count"].to_i, dependencies: codes.join(", "))
      # `linked` non passa di qui: la sua frase dipende da chi legge (CYRA-789) → linked_sentence.
      # Dipendenze (CYRA-82): il `data` porta lo snapshot {code, title} del blocker; la frase mostra
      # il code (il title resta nel data per audit, come per gli altri snapshot umani).
      when "dependency_added", "dependency_removed"
        base.merge(ticket: @event.data["code"])
      # CYRA-675 — il ticket si è chiuso perché il lavoro era già scritto. La frase dice DOVE: senza i
      # file, «era già fatto» è una parola d'onore, e una chiusura automatica va poter rimessa in
      # discussione da chi la legge. Il riassunto per esteso resta nel dato e nella scheda Automazione,
      # come per la motivazione di un rifiuto: in timeline ci sta una riga, non un racconto.
      when "already_done"
        paths = Array(@event.data["sources"]).filter_map { |source| source["path"] }
        base.merge(count: paths.size, files: activity_file_list(paths))
      # CYRA-868 — la consegna è passata da sola: la frase dice SU QUALI controlli, perché «era tutto
      # verde» senza i nomi è una parola d'onore. L'elenco completo resta nel dato dell'evento.
      when "autopilot_auto_approved"
        names = Array(@event.data["checks"]).map(&:to_s)
        base.merge(count: names.size, checks: activity_file_list(names))
      when "branch_created"
        base.merge(branch: @event.data["branch"])
      when "pull_request_opened", "pull_request_merged", "pull_request_closed", "pull_request_autoclose_declined",
           "pull_request_conflict"
        base.merge(number: @event.data["number"])
      else
        base
      end
    end

    # The GitHub sync rows name the issue, who did it on GitHub, which fields and where it was headed. CYRA-1055
    def github_sentence
      fields = Array(@event.data["fields"]).map { |key| I18n.t("member.tickets.activity.field.#{key}", default: key.to_s) }
      I18n.t("member.tickets.activity.#{@event.action}", actor: actor_name, number: @event.data["number"],
             login: @event.data["login"].presence || "—", fields: fields.join(", "), to: @event.data["to"])
    end

    # I primi file, e quanti restano. Un elenco lungo in timeline diventa un muro, e la riga serve a
    # far capire dove guardare, non a essere esaustiva: il resto e nel dato dell'evento.
    def activity_file_list(paths, limit: 3)
      shown = paths.first(limit)
      return shown.join(" · ") if paths.size <= limit

      "#{shown.join(" · ")} #{I18n.t("member.tickets.activity.more_files", count: paths.size - limit)}"
    end

    # CYRA-1134 — names the machine; a stop with reason `pause_limit` is the system ending a pause past its limit.
    def work_steering_sentence
      key = @event.action
      key = "agent_work_stopped_pause_limit" if key == "agent_work_stopped" && @event.data["reason"] == "pause_limit"
      host = @event.data["host"].presence || I18n.t("member.tickets.activity.a_machine")
      I18n.t("member.tickets.activity.#{key}", actor: actor_name, host:)
    end

    # CYRA-1291, CYRA-1292 — what a delivery gate saw: which files, which proofs, which tests.
    def delivery_gate_sentence
      I18n.t("member.tickets.activity.#{@event.action}", **delivery_gate_details)
    end

    def delivery_gate_details
      case @event.action
      when "delivery_scope_outside_plan"
        { count: @event.data["outside_plan_count"].to_i, files: activity_file_list(Array(@event.data["outside_plan"])) }
      when "delivery_scope_tests_removed" then { files: removed_tests_summary }
      when "delivery_evidence_stopped", "delivery_evidence_would_stop" then { details: evidence_summary }
      when "delivery_checks_stopped", "delivery_checks_would_stop" then { details: required_checks_summary }
      when "delivery_review_stopped", "delivery_review_would_stop" then { engine: @event.data["engine"] }
      when "delivery_tester_stopped", "delivery_tester_would_stop" then { details: tester_summary }
      when "delivery_tester_ran" then { engine: @event.data["engine"], details: tester_outcome }
      when "delivery_tester_release_passed", "delivery_tester_release_missing" then { criteria: Array(@event.data["criteria"]).join(" · ") }
      when "plan_fast_lane_approved", "plan_fast_lane_would_approve" then { count: @event.data["files"].to_i }
      when "delivery_fast_lane_stopped" then { count: @event.data["files"].to_i, lines: @event.data["lines"].to_i }
      when "delivery_sensitive_stopped" then { files: activity_file_list(Array(@event.data["files"])) }
      else { files: scope_flagged_files }
      end
    end

    # Deleted test files by name; with none deleted, how many test lines went away.
    def removed_tests_summary
      removed = Array(@event.data["tests_removed"])
      return activity_file_list(removed) if removed.any?

      I18n.t("member.tickets.activity.scope_test_lines", count: -@event.data["tests_delta"].to_i)
    end

    # The required checks that did not pass; with none declared, that the repository names none.
    def required_checks_summary
      missing = Array(@event.data["missing"])
      return I18n.t("member.tickets.activity.checks_undeclared") if missing.empty?

      I18n.t("member.tickets.activity.checks_missing", checks: activity_file_list(missing))
    end

    # The criteria without a full proof, then the tests that failed or never ran.
    def evidence_summary
      criteria = (Array(@event.data["incomplete"]) + Array(@event.data["absent"])).uniq
      failed = @event.data["tests_failed"].to_i
      parts = []
      parts << I18n.t("member.tickets.activity.evidence_criteria", criteria: criteria.join(" · ")) if criteria.any?
      parts << I18n.t("member.tickets.activity.evidence_tests_failed", count: failed) if failed.positive?
      parts << I18n.t("member.tickets.activity.evidence_tests_not_run") if Array(@event.data["reasons"]).include?("tests_not_run")
      parts.join(" · ")
    end

    # CYAU-329 — why the Tester's outcome did not clear the delivery, one clause per reason.
    def tester_summary
      Array(@event.data["reasons"]).map do |reason|
        ids = Array(@event.data[reason == "tester_failed" ? "failed" : "missing"]).join(" · ")
        I18n.t("member.tickets.activity.tester_reasons.#{reason}", criteria: ids, engine: @event.data["engine"])
      end.join(" · ")
    end

    # What the Tester measured at delivery, proof by proof: passed, failed, not run.
    def tester_outcome
      %w[passed failed not_run].filter_map do |status|
        ids = Array(@event.data[status])
        I18n.t("member.tickets.activity.tester_outcomes.#{status}", criteria: ids.join(" · ")) if ids.any?
      end.join(" · ")
    end

    # An unreadable file list flags nothing by name: the sentence says so instead of showing an empty list.
    def scope_flagged_files
      paths = %w[sensitive data reserved].flat_map { |key| Array(@event.data[key]) }.uniq
      # CYRA-1221 — a run approved on a second-list topic that delivered no new tests.
      untested = Array(@event.data["reasons"]).include?("guarded_without_tests")
      return I18n.t("member.tickets.activity.scope_guarded_without_tests") if untested && paths.empty?

      flagged = paths.any? ? activity_file_list(paths) : I18n.t("member.tickets.activity.scope_files_unknown")
      untested ? [ flagged, I18n.t("member.tickets.activity.scope_guarded_without_tests") ].join("; ") : flagged
    end

    def dig(*keys)
      @event.data.dig(*keys)
    end
  end
end
