# frozen_string_literal: true

require "rails_helper"

# CYRA-1388 — a production release cancelled half way and resumed kept its start mark: no machine took it up
# again, and the project's production lane stayed held by a run nobody was working.
RSpec.describe Agents::Workflows::ResumeRelease do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:, with_agent_workflow: true) }
  let(:actor) { create(:account).tap { |account| create(:membership, account:, organization:) } }
  let(:workflow) do
    ticket.agent_workflow.tap do |w|
      w.update!(triaged_at: 6.hours.ago, planned_at: 5.hours.ago, approved_at: 5.hours.ago,
                autopilot_completed_at: 4.hours.ago, closer_staging_completed_at: 3.hours.ago,
                closer_staging_verified_at: 3.hours.ago, closer_production_started_at: 1.hour.ago,
                cancelled_at: 30.minutes.ago, cancellation_reason: "stopped by hand")
    end
  end

  def attempt_with(status)
    create(:agent_attempt, workflow:, organization:, phase: "closer_production", status:)
  end

  it "gives the release back to the machines when nobody is working it" do
    attempt_with(:cancelled)

    expect(described_class.call(workflow:, actor:)).to be_ok

    expect(workflow.reload).to have_attributes(cancelled_at: nil, closer_production_started_at: nil)
    expect(Agents::Workflows::ProductionLock.open?(workflow)).to be(false)
  end

  it "leaves the start mark of a release a machine is still working" do
    attempt_with(:running)

    described_class.call(workflow:, actor:)

    expect(workflow.reload).to have_attributes(cancelled_at: nil, closer_production_started_at: be_present)
  end

  it "refuses a run that was not interrupted between staging and production" do
    workflow.update!(cancelled_at: nil)

    expect(described_class.call(workflow:, actor:)).to be_err
  end
end
