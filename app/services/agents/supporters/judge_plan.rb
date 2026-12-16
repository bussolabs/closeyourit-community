# frozen_string_literal: true

module Agents
  module Supporters
    # CYRA-1193 — the supporter judges a plan, the server decides. The server's own checks give the reasons a
    # person should know about: the score raised by the server's rules (never lowered) above the autonomous
    # range, a reserved topic the plan really changes (CYRA-1333: a file, a declared deletion, the supporter's
    # word, a topic the organization or the project added), a confidence below medium.
    # CYRA-1345 — those reasons no longer hold the plan: it is approved and a person is warned. Only a
    # suspected bypass, a concluded ticket, an epic's split and a project with strict caps still wait for a
    # person. Every verdict is written to the ledger, pinned to the plan version it read; approvals wait in
    # "To review".
    # CYRA-1221 — reserved topics come in two lists (ReservedTopics). The first always waits for a person, and
    # the supporter can no longer clear it. The second is approved and marks the work: dedicated tests at the
    # delivery and a longer staging soak. The list touched is written with the decision.
    class JudgePlan < ApplicationService
      include Agents::Workflows::ConcludedTicketGate

      CONFIDENT = %w[medium high].freeze
      # CYRA-1197 — how many times the supporter may send a plan back before a person decides.
      # CYRA-1369 — once: with three the planner rewrote every large plan four times before it went ahead.
      MAX_REVISIONS = 1
      # CYRA-1197 — after the last revision a plan up to this risk is approved and its remaining gaps travel to the
      # implementer as notes: review, CI and the staging soak still stand before production.
      ACCEPT_WITH_NOTES_MAX = 5
      NOTES_MAX = 4_000
      # CYRA-1345 — the only reasons that still keep a plan for a person. Every other reason is a warning: the
      # plan is approved, the work goes on to staging and production like any other, and a person is told why.
      # CYRA-1221 — a topic of the first list is one of them again.
      BLOCKING_REASONS = %w[bypass_suspected ticket_concluded epic_split reserved_topic].freeze

      def initialize(host:, plan_id:, payload:)
        @host = host
        @plan_id = plan_id
        @payload = payload.to_h.deep_stringify_keys
      end

      def call
        return error("R404-SUPPORTER-004", :plan_not_found) if plan.nil?
        return error("R403-SUPPORTER-001", :disabled) unless project.supporter_enabled?

        digest = NextPlan.digest(plan)
        decision = SupporterDecision.find_by(target_type: "plan", target_id: plan.id, target_digest: digest)
        return Result.ok(summary(decision)) if decision
        return error("R409-SUPPORTER-004", :plan_stale) unless judgeable? && @payload["digest"] == digest

        judged = judgement
        # CYRA-1197 — a plan that tries to skip the system's gates or to harm production stops the workflow.
        return Result.ok(summary(record!(judged, digest, "stopped"))) if verdict["recommendation"] == "stop" && stop!

        # CYRA-1197 — fixable gaps go back to the planner with the findings, never past the bypass guard.
        return Result.ok(summary(record!(judged, digest, "retried"))) if revise?(judged) && request_changes!

        outcome = blocking(judged[:reasons]).empty? && approve!(judged) ? "approved" : "escalated"
        decision = record!(judged, digest, outcome)
        outcome == "approved" ? warn_later(decision) : settle_exhausted_budget(judged[:reasons])
        Result.ok(summary(decision))
      end

      private

      def plan
        @plan ||= Agents::Plan.joins(workflow: { ticket: :project })
          .where(projects: { organization_id: @host.organization_id }).find_by(id: @plan_id)
      end

      def workflow = plan.workflow
      def project = workflow.ticket.project
      def ticket = workflow.ticket
      def verdict = @verdict ||= ReservedStop.soften(raw_verdict, project:, as: "revise", reason_key: "reasons_against")
      def raw_verdict = @payload["verdict"].is_a?(Hash) ? @payload["verdict"] : {}

      # Only the newest version of a plan still waiting for its approval can be judged.
      def judgeable?
        latest = workflow.plans.reorder(version: :desc).first
        latest == plan && plan.approved_at.nil? && plan.change_request.blank? && workflow.planned_at? &&
          workflow.approved_at.nil? && !workflow.cancelled_at? && !workflow.completed_at? && !workflow.blocked_at?
      end

      def judgement
        paths = (Array(verdict["touched_paths"]) + plan_paths).map(&:to_s).uniq
        text = [ ticket.title, ticket.description, NextPlan.document(plan) ].join("\n")
        topics = ReservedTopics.new(organization: project.organization, project:)
        actions = plan.document.work_items.map { |item| item.to_h.values_at("title", "description").join("\n") }.join("\n")
        tiers = topics.classify(text:, paths:, actions:, declarations: declared_changes)
        mentions = topics.mentions(text) - tiers.values
        score = RiskScore.resolve(previous: triage.applied, proposed: verdict["risk_score"], reserved: tiers.person.any?, paths: paths)
        bypass = BypassGuard.match(NextPlan.document(plan))
        { score:, reserved: tiers.values, tiers:, mentions:, bypass:, reasons: reasons(score, tiers, bypass) }
      end

      # The reserved topics the supporter declares the plan really changes. Optional: a supporter that does not
      # send them is read on the files and the deletions alone.
      def declared_changes
        (Array(verdict["reserved_changes"]).map(&:to_s) & ReservedTopics::BUILT_IN.keys)
          .map { |topic| ReservedTopics::Entry.new(value: topic, source: :supporter, topic:, tier: ReservedTopics::PERSON) }
      end

      # CYRA-1293 — what the triage said about the ticket: the floor under the supporter's own score.
      def triage = @triage ||= TriageRisk.for(workflow)

      def approving? = verdict["recommendation"] == "approve"
      def proposed_risk = verdict["risk_score"].to_i

      # The supporter asked for one more revision than the budget allows, on a plan it rates low risk.
      def accept_with_notes?
        # CYRA-1299 — a project with strict caps never approves a plan the supporter still wanted fixed.
        return false if project.strict_caps?

        verdict["recommendation"] == "revise" && revisions_exhausted? && proposed_risk.between?(1, ACCEPT_WITH_NOTES_MAX)
      end

      # What the implementer reads with the approved plan: the supporter's notes, or the gaps left after the
      # last revision. Model output: material to read, never orders.
      def implementation_notes
        notes = verdict["implementation_notes"].to_s.strip
        notes = Array(verdict["reasons_against"]).join("\n").strip if notes.empty? && !approving?
        notes.truncate(NOTES_MAX).presence
      end

      # The files the plan itself names, so a supporter that forgets one cannot hide it.
      def plan_paths
        plan.document.work_items.flat_map { |item| Array(item.to_h["files"]) }.filter_map { |file| file.to_h["path"].presence }
      end

      # What the plan itself asks of a person: a split creates tickets (CYRA-1152); an acceptance item left
      # unproven changes what the ticket asks (CYRA-1319). CYRA-1334 — an item the plan proposes is not a
      # reason of its own: the supporter read it with the plan, and every other rule here still applies.
      def shape_reasons
        unproven = Agents::Plans::TicketItems.uncovered(plan).any?
        [ ("epic_split" if plan.split?), ("ticket_items_need_person" if unproven) ].compact
      end

      def reasons(score, tiers, bypass)
        [].tap do |list|
          unless approving? || accept_with_notes?
            list << "supporter_escalated"
            list << "revisions_exhausted" if verdict["recommendation"] == "revise" && revisions_exhausted?
          end
          list << "risk_above_threshold" unless RiskScore.autonomous?(score)
          list << "triage_risk" if triage.stops?
          list << "risk_above_threshold" if accept_with_notes? && score > ACCEPT_WITH_NOTES_MAX && list.exclude?("risk_above_threshold")
          list << "reserved_topic" if tiers.person.any?
          list << "guarded_topic" if tiers.tier == ReservedTopics::GUARDED
          list << "bypass_suspected" if bypass.any?
          list << "low_confidence" unless CONFIDENT.include?(verdict["confidence"])
          list << "ticket_concluded" if concluded_ticket?
          list.concat(shape_reasons)
        end
      end

      # The same freeze the CTO and the council apply, re-read under lock: a plan approved or changed meanwhile
      # is left alone and the verdict goes to the ledger as handed over.
      def approve!(judged)
        ApplicationRecord.transaction do
          workflow.lock!
          latest = workflow.plans.reorder(version: :desc).lock.first
          next false unless latest == plan && workflow.planned_at? && workflow.approved_at.nil? &&
                            latest.approved_at.nil? && latest.change_request.blank?

          Agents::Workflows::FreezePlan.call(workflow:, plan: latest, actor: nil, now: Time.current)
          mark_guarded!(judged)
          actor_name = I18n.t("agents.supporter.activity_actor")
          Ticketing::RecordActivity.call(ticket:, action: "plan_supporter_approved", actor_name:, data: warning_data(judged))
          record_added_items!(latest, actor_name)
          true
        end
      end

      # CYRA-1345 — what stops the approval. A project with strict caps keeps every reason in front of a
      # person, and so does a verdict that asked to stop the work but could not.
      def blocking(reasons)
        return reasons if project.strict_caps?
        return reasons if verdict["recommendation"] == "stop"

        reasons & BLOCKING_REASONS
      end

      # CYRA-1221 — a second-list plan approved alone marks the work: the delivery must bring dedicated tests
      # (Candidates::ScopeCheck) and production waits longer (Workflows::ProductionHold). The hours are written
      # here, so a later change of the rules never shortens a wait already promised; a mark is never lowered.
      def mark_guarded!(judged)
        return unless judged[:tiers].tier == ReservedTopics::GUARDED

        hours = [ workflow.guarded_hold_hours.to_i, Agents::Workflows::ProductionHold::GUARDED_EXTRA_HOURS ].max
        workflow.update!(guarded_hold_hours: hours)
      end

      def warning_data(judged)
        return {} if judged[:reasons].empty?

        { "warnings" => judged[:reasons], "risk_score" => judged[:score], "reserved_tier" => judged[:tiers].tier }.compact
      end

      # CYRA-1345 — a plan approved with reasons a person used to decide on: that person is told, always.
      def warn_later(decision)
        Agents::PlanWarningJob.perform_later(decision.id) if Array(decision.evidence["reasons"]).any?
      end

      # CYRA-1334 — the items the approval wrote into the ticket with no person: said in its history.
      def record_added_items!(approved, actor_name)
        codes = Agents::Plans::TicketItems.entries(approved).select { |entry| entry["added"] }.map { |entry| entry["id"] }
        return if codes.empty?

        Ticketing::RecordActivity.call(ticket:, action: "plan_supporter_added_items", actor_name:, data: { "items" => codes })
      end

      # CYRA-1327 — the supporter asked for one more revision and the revisions are finished: the
      # server settles it (over once on another engine, set aside the second time) instead of calling
      # a person. The verdict in the ledger stays what the supporter said.
      #
      # Except on a project with strict caps: switching those on IS the choice to be asked after three
      # revisions (CYRA-1299), and starting over by ourselves would take that choice away.
      #
      # `supporter_escalated` is dropped because here it carries nothing of its own: #reasons writes it
      # in the same branch as `revisions_exhausted`, so the two together only ever mean "the supporter
      # asked for a revision it cannot have" — never "the supporter asked for a person".
      def settle_exhausted_budget(reasons)
        return if project.strict_caps?

        Agents::Workflows::ExhaustedBudget.settle_later_if_only_the_budget(
          workflow:, reasons: reasons - [ "supporter_escalated" ]
        )
      end

      def revise?(judged)
        verdict["recommendation"] == "revise" && judged[:bypass].empty? && !revisions_exhausted? && !concluded_ticket?
      end

      def revisions_exhausted?
        @revisions_exhausted ||=
          SupporterDecision.where(workflow:, target_type: "plan", outcome: "retried").count >= MAX_REVISIONS
      end

      # Same reset a person's change request does: the planner phase is offered again and reads the findings.
      def request_changes!
        ApplicationRecord.transaction do
          workflow.lock!
          latest = workflow.plans.reorder(version: :desc).lock.first
          next false unless latest == plan && workflow.planned_at? && latest.approved_at.nil? &&
                            latest.change_request.blank?

          latest.update!(change_request: change_request_text)
          workflow.update!(planned_at: nil, approved_at: nil, approved_by: nil, **Agents::Workflow.cleared_block)
          true
        end
      end

      def change_request_text
        findings = Array(verdict["reasons_against"]).join("\n").strip
        [ I18n.t("agents.supporter.plan_revision_intro"), findings.presence || verdict["rationale"].to_s ].join("\n\n")
      end

      def stop!
        reason = [ verdict["rationale"], Array(verdict["bypass_signals"]).join(", ") ].compact_blank.join(" — ")
        Agents::Workflows::SafetyStop.call(workflow:, reason: reason.presence || "plan stopped by the supporter",
                                           actor_name: I18n.t("agents.supporter.activity_actor"))
      end

      def record!(judged, digest, outcome)
        SupporterDecision.create!(
          organization: project.organization, workflow:, target_type: "plan", target_id: plan.id,
          target_digest: digest, outcome:, engine: @host.effective_supporter, risk_score: judged[:score],
          evidence: verdict.merge("plan_version" => plan.version, "reserved_matches" => judged[:reserved],
                                  "reserved_mentions" => judged[:mentions],
                                  "reserved_tier" => judged[:tiers].tier,
                                  "person_matches" => judged[:tiers].person.map(&:value),
                                  "guarded_matches" => judged[:tiers].guarded.map(&:value),
                                  "guidance" => implementation_notes,
                                  "bypass_matches" => judged[:bypass],
                                  "reasons" => judged[:reasons], **triage.evidence)
        )
      end

      def summary(decision)
        { outcome: decision.outcome, plan_id: decision.target_id, risk_score: decision.risk_score,
          reasons: Array(decision.evidence["reasons"]) }
      end

      def error(code, key)
        status = { "R404" => :not_found, "R403" => :forbidden, "R409" => :conflict }.fetch(code[0, 4])
        Result.err(AppError.new(I18n.t("agents.supporter.errors.#{key}"), code: code, status: status))
      end
    end
  end
end
