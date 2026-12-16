# frozen_string_literal: true

require "rails_helper"

# CYRA-1424 — where the project has a staging channel, the wait before production counts from the trial
# release that went through on staging, not from the merge. Without one recorded production does not start,
# even at 0 hours. The queue and the claim read the same rule; projects without a channel are unchanged.
RSpec.describe "CYRA-1424 — the wait counts from the trial release" do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:, key: "CYAU") }
  let!(:repository) { create(:github_repository, project:) }
  let(:host) { host_ready_for(project) }

  before { versioni_uscite("v1.0.0") }

  def host_ready_for(target)
    service_account = Accounts::Service::Create.call(organization:, name: "Host SA #{SecureRandom.hex(3)}",
                                                     project_ids: [ target.id ]).value
    create(:agent_host, organization:, service_account:, last_heartbeat_at: Time.current,
                        repositories: [ target.key ], runtimes: [ { "name" => "claude", "present" => true } ])
  end

  def link_staging_channel!
    staging = create(:environment, organization:, code: "staging")
    project.environments << staging
    repository.update!(staging_environment: staging)
    # The test account rule (CYRA-1304) is not under test here.
    project.update!(test_access_not_needed: "1")
  end

  # Merged and tagged: the staging check is written, the beta tag declared.
  # CYRA-1427 — `checked_at`: the last full check of the staging history, by default just now.
  def merged(verified_at:, deployed_at: nil, checked_at: Time.current)
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    pronta_per!(ticket.agent_workflow, "closer_production")
    ticket.agent_workflow.update!(closer_staging_verified_at: verified_at, closer_staging_deployed_at: deployed_at,
                                  staging_history_checked_at: (checked_at if deployed_at))
    create(:agent_attempt, workflow: ticket.agent_workflow, organization:, phase: "closer_staging",
                           status: :approved,
                           result: { "code" => ticket.code, "state" => "staging-released",
                                     "tag" => "v1.0.0-beta.1", "commit" => "a" * 40 })
    ticket
  end

  def queue_head(now: Agents::Leases::Clock.current) = Agents::TicketQueues::Candidates.new(project:, host:, now:).head_id

  def reason(ticket, now:) = Agents::Workflows::ProductionHold.reason(ticket.agent_workflow.reload, now:)

  def claim(ticket)
    token = Agents::TicketQueues::Selection.issue(ticket:, host:)
    Agents::TicketQueues::Claim.call(organization:, host:, selection_token: token,
                                     params: { host_id: host.id, run_id: "run-1", ttl_seconds: 3600 })
  end

  context "with a staging channel" do
    before { link_staging_channel! }

    it "adds the guarded hours to deployment time and requires history through the extended deadline" do
      start = Time.current.change(usec: 0) - 27.hours
      deadline = start + 26.hours
      ticket = merged(verified_at: start - 1.day, deployed_at: start, checked_at: deadline - 1.second)
      ticket.agent_workflow.update!(guarded_hold_hours: 24)

      expect(queue_head(now: deadline)).to be_nil
      expect(reason(ticket, now: deadline)).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
      expect(claim(ticket)).to be_err

      ticket.agent_workflow.update!(staging_history_checked_at: deadline)
      expect(queue_head(now: deadline - 1.second)).to be_nil
      expect(reason(ticket, now: deadline - 1.second)).to eq(reason: "staging_soak", until: deadline, guarded: true)
      expect(queue_head(now: deadline)).to eq(ticket.id)
      expect(reason(ticket, now: deadline)).to be_nil
      expect(claim(ticket)).to be_ok
    end

    it "holds queue and claim after a failed check even if a past check was good" do
      ticket = merged(verified_at: 4.hours.ago, deployed_at: 3.hours.ago, checked_at: 10.minutes.ago)
      ticket.agent_workflow.update!(closer_staging_last_error_code: "staging_deploy_unreadable")

      expect(queue_head).to be_nil
      expect(reason(ticket, now: Time.current)).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
      expect(claim(ticket)).to be_err
    end

    # AC-1 — a two-hour wait and a trial release at 17:43:17: production not before 19:43:17.
    it "holds production until exactly two hours after the trial release" do
      deployed = Time.zone.parse("2026-12-14 17:43:17")
      ticket = merged(verified_at: deployed - 5.minutes, deployed_at: deployed,
                      checked_at: Time.zone.parse("2026-12-14 19:43:17"))
      just_before = Time.zone.parse("2026-12-14 19:43:16")
      on_time = Time.zone.parse("2026-12-14 19:43:17")

      expect(queue_head(now: just_before)).to be_nil
      expect(reason(ticket, now: just_before)).to eq(reason: "staging_soak", until: on_time)
      allow(Agents::Leases::Clock).to receive(:current).and_return(just_before)
      expect(claim(ticket)).to be_err
      allow(Agents::Leases::Clock).to receive(:current).and_return(on_time)
      expect(queue_head(now: on_time)).to eq(ticket.id)
      expect(reason(ticket, now: on_time)).to be_nil
      expect(claim(ticket)).to be_ok
    end

    # The merge is older than the window: only the trial release counts.
    it "does not count the wait from the merge" do
      ticket = merged(verified_at: 3.hours.ago, deployed_at: 30.minutes.ago)

      expect(queue_head).to be_nil
      expect(reason(ticket, now: Time.current)).to include(reason: "staging_soak")
    end

    # AC-2 — merged and tagged, with no trial release gone through: the wait does not start.
    it "does not start the wait on a merge and a tag without a trial release" do
      ticket = merged(verified_at: 5.hours.ago)

      expect(queue_head).to be_nil
      expect(Agents::TicketQueues::HoldReason.call(ticket:)).to eq(:staging_deploy)
      outcome = claim(ticket)
      expect(outcome).to be_err
      expect(outcome.error.code).to eq("R409-QUEUE-007")
      expect(outcome.error.details).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
      expect(Agents::Lease.where(ticket:)).not_to exist
    end

    # AC-4 — 0 hours: production still waits for the trial release, then starts at once.
    it "waits for the trial release even with a 0-hour wait" do
      project.update!(production_hold_hours: 0)
      ticket = merged(verified_at: 1.minute.ago)

      expect(queue_head).to be_nil
      expect(claim(ticket)).to be_err

      ticket.agent_workflow.update!(closer_staging_deployed_at: 10.seconds.ago, staging_history_checked_at: Time.current)

      expect(queue_head).to eq(ticket.id)
      expect(claim(ticket)).to be_ok
    end

    it "lets the other phases go on while production waits for the trial release" do
      merged(verified_at: 5.hours.ago)
      to_triage = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)

      expect(queue_head).to eq(to_triage.id)
    end

    it "still holds on a new staging error after the wait" do
      ticket = merged(verified_at: 4.hours.ago, deployed_at: 3.hours.ago)
      group = create(:error_group, project:, first_seen_at: 1.hour.ago)
      create(:error_event, group:, environment: "staging", occurred_at: 1.hour.ago)

      expect(queue_head).to be_nil
      expect(reason(ticket, now: Time.current)).to eq(reason: "staging_errors", error_group_id: group.id)
    end

    it "claims as usual once the wait after the trial release is over" do
      ticket = merged(verified_at: 4.hours.ago, deployed_at: 3.hours.ago)

      expect(queue_head).to eq(ticket.id)
      expect(claim(ticket)).to be_ok
    end

    # CYRA-1427 AC-1 — staging no longer holds the work: the start of the wait is cleared, and the queue and
    # the claim both stay still, with the same reason.
    it "holds queue and claim while staging does not hold the work" do
      ticket = merged(verified_at: 4.hours.ago, deployed_at: 3.hours.ago)
      ticket.agent_workflow.update!(closer_staging_deployed_at: nil, staging_history_checked_at: Time.current)

      expect(queue_head).to be_nil
      outcome = claim(ticket)
      expect(outcome).to be_err
      expect(outcome.error.details).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
    end

    # CYRA-1427 R-2 — the wait is over but no full check of staging came after its end: both stay still, until
    # one does. The SQL of the queue and the Ruby of the claim give the same answer at every step.
    it "holds queue and claim until a full check of staging came after the end of the wait" do
      deployed = 3.hours.ago.change(usec: 0)
      ticket = merged(verified_at: 4.hours.ago, deployed_at: deployed, checked_at: deployed + 2.hours - 1.second)

      expect(queue_head).to be_nil
      expect(reason(ticket, now: Time.current)).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
      expect(claim(ticket)).to be_err

      ticket.agent_workflow.update!(staging_history_checked_at: deployed + 2.hours)

      expect(queue_head).to eq(ticket.id)
      expect(reason(ticket, now: Time.current)).to be_nil
      expect(claim(ticket)).to be_ok
    end

    it "holds queue and claim when no full check of staging ever ran" do
      ticket = merged(verified_at: 4.hours.ago, deployed_at: 3.hours.ago, checked_at: nil)

      expect(queue_head).to be_nil
      expect(reason(ticket, now: Time.current)).to eq(reason: Agents::Workflows::ProductionHold::STAGING_DEPLOY)
      expect(claim(ticket)).to be_err
    end
  end

  # AC-2 — a project without a staging channel keeps counting from the merge, with no trial release needed.
  context "without a staging channel" do
    it "counts the wait from the merge, as before" do
      ticket = merged(verified_at: 3.hours.ago)

      expect(Agents::Workflows::ProductionHold.deploy_gated?(project)).to be(false)
      expect(queue_head).to eq(ticket.id)
      expect(claim(ticket)).to be_ok
    end

    # CYRA-1427 — without a staging channel no check of staging history is ever needed.
    it "does not ask for a check of staging history" do
      ticket = merged(verified_at: 3.hours.ago)

      expect(ticket.agent_workflow.reload.staging_history_checked_at).to be_nil
      expect(reason(ticket, now: Time.current)).to be_nil
    end

    it "starts a 0-hour release right after the merge" do
      project.update!(production_hold_hours: 0)
      ticket = merged(verified_at: 1.minute.ago)

      expect(queue_head).to eq(ticket.id)
    end
  end
end

# CYRA-1424 AC-5 — the ticket card says production waits for the trial release, then the end counted from it.
RSpec.describe Member::AutomationSummary, "the wait for the trial release" do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let!(:repository) { create(:github_repository, :with_env_mapping, project:) }

  def merged(deployed_at: nil)
    ticket = create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true)
    pronta_per!(ticket.agent_workflow, "closer_production")
    ticket.agent_workflow.update!(closer_staging_verified_at: 3.hours.ago, closer_staging_deployed_at: deployed_at)
    ticket
  end

  def line(ticket) = described_class.new(workflow: ticket.agent_workflow.reload, attempts: [], decides: true).stopped

  def text(key, **values) = I18n.t("member.tickets.automation.summary.stopped.#{key}", **values)

  it "says it waits for the trial release while none went through" do
    expect(line(merged)).to eq(text("production_staging_deploy"))
  end

  it "says the end of the wait counted from the trial release" do
    ticket = merged(deployed_at: 30.minutes.ago)

    deployed = ticket.agent_workflow.reload.closer_staging_deployed_at
    at = I18n.l(deployed + Agents::Workflows::ProductionHold::DEFAULT_HOURS.hours, format: :short)
    expect(line(ticket)).to eq(text("production_soak", at:))
  end
end
