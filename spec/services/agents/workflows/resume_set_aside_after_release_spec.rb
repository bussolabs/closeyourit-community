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
