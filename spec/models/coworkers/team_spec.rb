# frozen_string_literal: true

require "rails_helper"

RSpec.describe Coworkers::Team do
  let(:organization) { create(:organization) }
  let(:member) { create(:membership, organization:, role: :owner) }
  let(:owner) { member.account }
  let(:team) { described_class.create!(name: "LegalBloom", organization:, created_by: owner) }
  let(:project) { create(:project, organization:) }
  let(:role) do
    team.roles.create!(organization:, visibility: "team", role_enabled: true, account: owner, name: "Reader", instructions: "Review")
  end

  it "rejects cross-organization ownership, membership, project links and role assignments" do
    foreign = create(:membership, role: :owner)
    expect(described_class.new(name: "Other", organization:, created_by: foreign.account)).not_to be_valid
    expect(team.memberships.build(membership: foreign)).not_to be_valid
    expect(team.links.build(project: create(:project, organization: foreign.organization))).not_to be_valid
    expect(role.update(organization: foreign.organization)).to be(false)
    expect(role.errors.details[:team]).to include(error: :invalid)
    expect(team.update(organization: foreign.organization)).to be(false)
  end

  it "refuses cross-team grants and rejects a mixed project and role identity" do
    other = described_class.create!(name: "Other", organization:, created_by: owner)
    link = other.links.create!(project:)
    expect(role.grants.build(team_project: link)).not_to be_valid
    expect(role.update(project:)).to be(false)
    expect(role.errors.details[:team]).to include(error: :invalid)
    expect(role.reload.update(team: other)).to be(false)
    expect(role.reload.update(team: nil, visibility: "personal", role_enabled: nil)).to be(false)
    expect(role.reload.update(role_enabled: nil)).to be(false)
  end

  it "enforces mutually exclusive assignments even when validations are skipped" do
    expect(role).to be_persisted
    expect do
      ApplicationRecord.transaction(requires_new: true) { role.update_columns(project_id: project.id) }
    end.to raise_error(ActiveRecord::StatementInvalid, /coworkers_puckies_assignment/)
    expect do
      ApplicationRecord.transaction(requires_new: true) { role.update_columns(visibility: "personal") }
    end.to raise_error(ActiveRecord::StatementInvalid, /coworkers_puckies_assignment/)
  end

  it "keeps each membership, project and grant unique, and cascades only dependent links" do
    team.memberships.create!(membership: member)
    link = team.links.create!(project:)
    role.grants.create!(team_project: link)
    expect(team.memberships.build(membership: member)).not_to be_valid
    expect(team.links.build(project:)).not_to be_valid
    expect(role.grants.build(team_project: link)).not_to be_valid
    expect { team.destroy! }.to raise_error(ActiveRecord::DeleteRestrictionError)
    expect { link.delete }.to change { Connections::PuckProject.where(puck: role).count }.from(1).to(0)
    expect(role.reload).to be_persisted
    role.destroy!
    expect { team.reload.destroy! }.to change { Connections::CoworkerMembership.where(team:).count }.from(1).to(0)
    expect(project.reload).to be_persisted
    expect(member.reload).to be_persisted
  end

  it "does not accept an enabled or disabled role flag on a personal Puck" do
    [ true, false ].each do |role_enabled|
      personal = Coworkers::Puck.new(account: owner, organization:, name: "Personal", instructions: "Help", role_enabled:)
      expect(personal).not_to be_valid
      expect(personal.errors[:role_enabled]).to be_present
    end
  end
end
