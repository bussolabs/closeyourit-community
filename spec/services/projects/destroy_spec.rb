# frozen_string_literal: true

require "rails_helper"

# CYRA-1399 — a project takes its repository with it, all in one go, and only its own.
RSpec.describe Projects::Destroy do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let!(:repository) { create(:github_repository, project:) }
  let!(:ticket) { create(:ticket, project:, organization:) }
  let!(:other_repository) { create(:github_repository, project: create(:project, organization:)) }

  it "removes the project with its tickets and its repository" do
    expect(described_class.call(project:)).to be_ok

    expect(Projects::Project.exists?(project.id)).to be(false)
    expect(Ticketing::Ticket.exists?(ticket.id)).to be(false)
    expect(Github::Repository.exists?(repository.id)).to be(false)
  end

  it "leaves the other projects' repository alone" do
    described_class.call(project:)

    expect(Github::Repository.exists?(other_repository.id)).to be(true)
  end

  it "keeps everything when a part of the project cannot go" do
    allow_any_instance_of(Github::Repository).to receive(:destroy).and_raise(ActiveRecord::RecordNotDestroyed)

    expect { described_class.call(project:) }.to raise_error(ActiveRecord::RecordNotDestroyed)

    expect(Projects::Project.exists?(project.id)).to be(true)
    expect(Ticketing::Ticket.exists?(ticket.id)).to be(true)
  end
end
