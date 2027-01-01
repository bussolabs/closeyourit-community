# frozen_string_literal: true

require "rails_helper"

RSpec.describe Projects::Moves::Github do
  let(:source) { create(:organization) }
  let(:destination) { create(:organization) }
  let(:project) { create(:project, organization: source) }
  let(:subject_) { Projects::Moves::Subject.new(project) }
  let!(:repository) { create(:github_repository, project:) }

  it "lists nothing for a project without a repository" do
    bare = Projects::Moves::Subject.new(create(:project, organization: source))
    expect(described_class.preview(bare)).to be_empty
  end

  it "previews the repository as detached: no stored list tells what the destination installation sees" do
    create(:github_installation, organization: destination)

    expect(described_class.preview(subject_))
      .to contain_exactly({ table: "github_repositories", count: 1 })
  end

  it "removes the link on apply, with its branches and pull requests" do
    create(:github_branch, repository:)

    described_class.apply!(subject_)

    expect(Github::Repository.exists?(repository.id)).to be(false)
    expect(Github::Branch.where(repository_id: repository.id)).to be_empty
  end
end
