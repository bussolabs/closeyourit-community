# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Error summary destination", type: :request do
  it "opens the visible list despite remembered filters and an old time range" do
    organization = create(:organization)
    account = create(:account)
    create(:membership, organization: organization, account: account, role: :member)
    project = create(:project, organization: organization)
    create(:project_membership, project: project, account: account)
    visible_group = create(:error_group, project: project, status: :resolved, last_seen_at: 60.days.ago)
    hidden_project = create(:project, organization: organization)
    hidden_group = create(:error_group, project: hidden_project)
    post login_path, params: { email: account.email, password: "Secret123!" }
    get member_monitoring_error_groups_path, params: { ft: 1, status: "unresolved", q: "no match", range: "30m" }

    get Notifications::Link.error_summary_path

    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css("[data-test='error-group-title-#{visible_group.id}']")).to be_present
    expect(page.at_css("[data-test='error-group-title-#{hidden_group.id}']")).to be_nil
  end
end
