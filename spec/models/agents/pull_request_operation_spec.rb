# frozen_string_literal: true

require "rails_helper"

RSpec.describe Agents::PullRequestOperation do
  let(:ticket) { create(:ticket, with_agent_workflow: true) }
  let(:workflow) { ticket.agent_workflow }
  let(:repository) { create(:github_repository, project: ticket.project) }
  let(:candidate) { create(:agent_delivery_candidate, workflow:, repository:, repository_full_name: repository.full_name) }

  it "records provenance once and retains it across workflow replacement" do
    record = described_class.record!(candidate)
    expect(described_class.record!(candidate)).to eq(record)
    original_id = workflow.id
    workflow.update!(cancelled_at: Time.current)
    Agents::Workflows::Restart.call(workflow:, actor: nil, by_server: true)
    expect(record.reload).to have_attributes(origin_workflow_id: original_id, origin_attempt_id: candidate.attempt_id,
                                            workflow_id: ticket.reload.agent_workflow.id, desired_state: "open")
  end

  it "does not adopt a repository from another project in the same organization" do
    other = create(:github_repository, project: create(:project, organization: ticket.project.organization))
    candidate.update!(repository: other, repository_full_name: other.full_name)
    expect(described_class.record!(candidate)).to be_nil
    expect(described_class.where(ticket:)).to be_empty
  end

  it "does not adopt a delivery without a tenant-scoped repository" do
    candidate.update!(repository: nil)
    expect(described_class.record!(candidate)).to be_nil
  end

  it "does not infer provenance from a ticket-linked webhook record" do
    create(:github_pull_request, ticket:, repository:)
    Agents::Workflows::Cancel.call(workflow:, actor: nil, by_server: true, reason: "Stop")
    expect(described_class.where(ticket:)).to be_empty
  end

  it "does not adopt deliveries that predate the provenance record" do
    candidate
    Agents::Workflows::Cancel.call(workflow:, actor: nil, by_server: true, reason: "Stop")
    expect(described_class.where(ticket:)).to be_empty
  end

  it "recovers pending jobs only, including after a missed enqueue" do
    record = described_class.record!(candidate)
    job = Agents::PullRequestOperationJob
    expect { job.perform_now }.not_to have_enqueued_job(job)
    Agents::Workflows::Cancel.call(workflow:, actor: nil, by_server: true, reason: "Stop")
    expect { job.perform_now }.to have_enqueued_job(job).with(record.id).once
  end

  it "does not request a close when cancellation is unauthorized" do
    record = described_class.record!(candidate)
    key = record.operation_key
    outsider = create(:account)
    result = Agents::Workflows::Cancel.call(workflow:, actor: outsider, reason: "Stop")
    expect(result).to be_err
    expect(record.reload).to have_attributes(desired_state: "open", operation_key: key)
    expect(workflow.reload.cancelled_at).to be_nil
  end

  it "does not request a reopen when restart is unauthorized" do
    record = described_class.record!(candidate)
    Agents::Workflows::Cancel.call(workflow:, actor: nil, by_server: true, reason: "Stop")
    key = record.reload.operation_key
    outsider = create(:account)
    expect(Agents::Workflows::Restart.call(workflow:, actor: outsider)).to be_err
    expect(record.reload).to have_attributes(desired_state: "closed", operation_key: key, workflow_id: workflow.id)
  end

  it "rolls back the pending operation with the cancellation" do
    described_class.record!(candidate)
    ApplicationRecord.transaction(requires_new: true) do
      Agents::Workflows::Cancel.call(workflow:, actor: nil, by_server: true, reason: "Stop")
      raise ActiveRecord::Rollback
    end
    expect(workflow.reload.cancelled_at).to be_nil
    expect(described_class.find_by!(ticket:).desired_state).to eq("open")
  end
end
