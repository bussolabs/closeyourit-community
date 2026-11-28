# frozen_string_literal: true

require "rails_helper"

# CYRA-1374 — the «the reviewer can approve too» switch is saved from the project and the group.
RSpec.describe "Reviewer can decide switch", type: :request do
  let(:organization) { create(:organization) }
  let(:owner) { create(:account) }
  let(:project) { create(:project, organization:) }

  before do
    create(:membership, account: owner, organization:, role: :owner)
    post login_path, params: { email: owner.email, password: "Secret123!" }
  end

  it "switches it on and off for the project" do
    patch member_project_settings_path(project), params: { reviewer_can_decide: "1" }, as: :json

    expect(response).to have_http_status(:no_content)
    expect(project.reload.reviewer_can_decide).to be(true)

    patch member_project_settings_path(project), params: { reviewer_can_decide: "0" }, as: :json

    expect(project.reload.reviewer_can_decide).to be(false)
  end

  it "shows the switch next to the CTO" do
    get member_project_settings_path(project)

    expect(response.body).to include('data-test="project-reviewer-can-decide-toggle"')
  end

  it "says when the group already switched it on" do
    project.update!(group: create(:group, organization:, reviewer_can_decide: true))

    get member_project_settings_path(project)

    expect(response.body).to include('data-test="project-reviewer-can-decide-by-group"')
    expect(response.body).not_to include('data-test="project-reviewer-can-decide-toggle"')
  end

  it "saves the switch from the group form" do
    group = create(:group, organization:)

    get edit_member_group_path(group)
    expect(response.body).to include('data-test="group-reviewer-can-decide"')

    patch member_group_path(group), params: { name: group.name, reviewer_can_decide: "1" }

    expect(group.reload.reviewer_can_decide).to be(true)
    expect(create(:project, organization:, group:).reviewer_can_decide_active?).to be(true)
  end
end
