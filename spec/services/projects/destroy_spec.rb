# frozen_string_literal: true

require "rails_helper"

# CYRA-1399 — il progetto porta via il suo repository: prima se ne vanno i numeri di versione e si
# svuota il legame delle consegne, nella stessa transazione, e solo per quel repository.
RSpec.describe Projects::Destroy do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let!(:repository) { create(:github_repository, project:) }
  let(:workflow) { create(:agent_workflow, ticket: create(:ticket, project:)) }
  let!(:candidate) do
    create(:agent_delivery_candidate, workflow:, attempt: create(:agent_attempt, workflow:, phase: "autopilot"),
                                      repository:)
  end
  let!(:assignment) { assigned_version(workflow, "closer_staging", version: "1.0.0") }

  let(:other_project) { create(:project, organization:) }
  let!(:other_repository) { create(:github_repository, project: other_project) }
  let(:other_workflow) { create(:agent_workflow, ticket: create(:ticket, project: other_project)) }
  let!(:other_candidate) do
    create(:agent_delivery_candidate, workflow: other_workflow,
                                      attempt: create(:agent_attempt, workflow: other_workflow, phase: "autopilot"),
                                      repository: other_repository)
  end
  let!(:other_assignment) { assigned_version(other_workflow, "closer_staging", version: "2.0.0") }

  it "removes the project with its repository and version numbers" do
    expect(described_class.call(project:)).to be_ok

    expect(Projects::Project.exists?(project.id)).to be(false)
    expect(Github::Repository.exists?(repository.id)).to be(false)
    expect(Agents::ReleaseAssignment.exists?(assignment.id)).to be(false)
    expect(Agents::DeliveryCandidate.where(id: candidate.id, repository_id: repository.id)).to be_empty
  end

  it "clears the delivery link before the repository goes" do
    allow(project).to receive(:destroy!).and_wrap_original do |original|
      expect(candidate.reload.repository_id).to be_nil
      original.call
    end

    described_class.call(project:)
  end

  it "leaves the other projects' repository, numbers and deliveries alone" do
    described_class.call(project:)

    expect(Github::Repository.exists?(other_repository.id)).to be(true)
    expect(other_assignment.reload.github_repository_id).to eq(other_repository.id)
    expect(other_candidate.reload.repository_id).to eq(other_repository.id)
  end

  it "rolls everything back when the destroy fails" do
    allow(project).to receive(:destroy!).and_raise(ActiveRecord::RecordNotDestroyed)

    expect { described_class.call(project:) }.to raise_error(ActiveRecord::RecordNotDestroyed)

    expect(Projects::Project.exists?(project.id)).to be(true)
    expect(Agents::ReleaseAssignment.exists?(assignment.id)).to be(true)
    expect(candidate.reload.repository_id).to eq(repository.id)
  end
end
