# frozen_string_literal: true

require "rails_helper"

# CYRA-1395 — a release of the project newer than the set-aside may carry the fix the run was waiting for.
RSpec.describe Agents::Workflows::ResumeSetAsideAfterRelease do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }

  def held_ticket(phase: "autopilot", on: project)
    create(:ticket, :agent_workable, organization:, project: on, with_agent_workflow: true).tap do |ticket|
      ticket.agent_workflow.update!(budget_restart_engine: "codex", blocked_at: 1.hour.ago, blocked_phase: phase,
                                    blocked_kind: "attempt_limit", blocked_reason: "attempt_limit: #{phase} failed 2 times",
                                    set_aside_at: 1.hour.ago)
    end
  end

  def release!(on: project, at: 1.minute.ago)
    create(:release, project: on, version: "v#{SecureRandom.hex(3)}", sha: SecureRandom.hex(20), created_at: at)
  end

  it "starts over a delivery set aside before the project's latest release" do
    ticket = held_ticket
    old = ticket.agent_workflow
    release!

    described_class.call

    expect(ticket.reload.agent_workflow.id).not_to eq(old.id)
    expect(ticket.events.where(action: "workflow_resumed_automatically").count).to eq(1)
  end

  it "waits while the project has released nothing since the set-aside" do
    ticket = held_ticket
    release!(at: 2.hours.ago)

    expect { described_class.call }.not_to(change { ticket.reload.agent_workflow.id })
  end

  it "does not count a version only seen in the errors: the CI never registered it" do
    ticket = held_ticket
    Projects::Release.track_event!(project:, version: "v9.9.9", environment: "production", occurred_at: Time.current)

    expect { described_class.call }.not_to(change { ticket.reload.agent_workflow.id })
  end

  it "leaves a run set aside on its plan: a release does not change a plan" do
    ticket = held_ticket(phase: "planner")
    release!

    expect { described_class.call }.not_to(change { ticket.reload.agent_workflow.id })
  end

  it "does not count a release of another project" do
    ticket = held_ticket
    release!(on: create(:project, organization:))

    expect { described_class.call }.not_to(change { ticket.reload.agent_workflow.id })
  end

  it "leaves a run stopped but not set aside: the supporter reads it" do
    ticket = held_ticket
    ticket.agent_workflow.update!(set_aside_at: nil)
    release!

    expect { described_class.call }.not_to(change { ticket.reload.agent_workflow.id })
  end

  it "keeps the per-ticket cap of automatic restarts" do
    ticket = held_ticket
    release!
    Agents::Workflows::ResumeSetAside::AUTOMATIC_LIMIT.times do
      Ticketing::RecordActivity.call(ticket:, action: "workflow_resumed_automatically", actor_name: "supporter")
    end

    expect { described_class.call }.not_to(change { ticket.reload.agent_workflow.id })
  end

  # CYRA-1403 — the fix a run waits for often ships in the machines, not in its project.
  describe "after the machines were updated" do
    def machine_on(version, organization: self.organization)
      create(:agent_host, organization:, automator_version: version)
    end

    context "when the worktree could not start before the mise fix" do
      def exhausted_ticket(at: Time.utc(2026, 12, 12, 14, 57), restarts: 2, failures: 4)
        ticket = held_ticket
        workflow = ticket.agent_workflow
        workflow.update!(blocked_at: at, set_aside_at: at, blocked_reason: "attempt_limit: autopilot machine faults 4 times")
        restarts.times { Ticketing::RecordActivity.call(ticket:, action: "workflow_resumed_automatically") }
        host = machine_on("0.71.7")
        failures.times do |index|
          create(:agent_attempt, organization:, workflow:, host:, phase: "autopilot", status: "failed",
                                 created_at: at - (index + 1).minutes, finished_at: at - index.minutes,
                                 failure_reason: "session ended without a delivery: status=failure, error=C001-EXEC-003, "                                                  "exit=1; log tail: mise ERROR https://mise.jdx.dev/cli/trust.html")
        end
        ticket
      end

      it "recovers once on a fixed machine even if both previous restarts were used" do
        ticket = exhausted_ticket
        machine_on("0.71.8")
        2.times { described_class.call }
        expect(ticket.events.where(action: "workflow_resumed_automatically").count).to eq(3)
      end

      it "keeps the cap for partial evidence, later failures and a third restart" do
        machine_on("0.72.2")
        [ exhausted_ticket(failures: 3), exhausted_ticket(at: Time.utc(2026, 12, 14)),
          exhausted_ticket(restarts: 3) ].each do |ticket|
          expect { described_class.call }.not_to(change { ticket.reload.agent_workflow.id })
        end
      end

      it "does not retry unrelated execution failures or safety stops" do
        machine_on("0.72.2")
        other = exhausted_ticket
        create(:agent_attempt, organization:, workflow: other.agent_workflow, phase: "autopilot", status: "failed",
                               failure_reason: "session ended without a delivery: status=failure")
        held = exhausted_ticket
        held.agent_workflow.update!(blocked_kind: "safety_stop")
        [ other, held ].each do |ticket|
          expect { described_class.call }.not_to(change { ticket.reload.agent_workflow.id })
        end
      end

      it "waits for the fix in this organization" do
        ticket = exhausted_ticket
        machine_on("0.71.7")
        machine_on("0.72.2", organization: create(:organization))
        expect { described_class.call }.not_to(change { ticket.reload.agent_workflow.id })
      end
    end

    it "starts over a delivery set aside on an older automator" do
      ticket = held_ticket
      ticket.agent_workflow.update!(set_aside_automator_version: "0.71.2")
      machine_on("0.71.3")

      described_class.call

      expect(ticket.events.where(action: "workflow_resumed_automatically").count).to eq(1)
    end

    it "waits while no machine runs a newer automator" do
      ticket = held_ticket
      ticket.agent_workflow.update!(set_aside_automator_version: "0.71.3")
      machine_on("0.71.3")

      expect { described_class.call }.not_to(change { ticket.reload.agent_workflow.id })
    end

    it "starts over a run set aside before the version was recorded" do
      ticket = held_ticket
      machine_on("0.71.3")

      expect { described_class.call }.to(change { ticket.reload.agent_workflow.id })
    end

    it "does not count the machines of another organization" do
      ticket = held_ticket
      ticket.agent_workflow.update!(set_aside_automator_version: "0.71.2")
      machine_on("0.71.3", organization: create(:organization))

      expect { described_class.call }.not_to(change { ticket.reload.agent_workflow.id })
    end

    it "starts over a run set aside on its plan: the planner runs in the machines" do
      ticket = held_ticket(phase: "planner")
      ticket.agent_workflow.update!(set_aside_automator_version: "0.71.2")
      machine_on("0.71.3")

      expect { described_class.call }.to(change { ticket.reload.agent_workflow.id })
    end

    it "leaves a run set aside on its plan when only the project released" do
      ticket = held_ticket(phase: "planner")
      ticket.agent_workflow.update!(set_aside_automator_version: "0.71.3")
      machine_on("0.71.3")
      release!

      expect { described_class.call }.not_to(change { ticket.reload.agent_workflow.id })
    end
  end
end
