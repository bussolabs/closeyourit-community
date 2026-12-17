# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Delivery without automated checks", type: :system, js: true do
  let(:org) { create(:organization) }
  let(:account) { create(:account) }
  let(:project) { create(:project, organization: org) }

  before do
    create(:membership, account:, organization: org, role: :owner)
    org.update_column(:cto_id, account.id)
    ticket = create(:ticket, organization: org, project:)
    workflow = create(:agent_workflow, ticket:, triage_requested_at: 2.days.ago, triaged_at: 1.day.ago,
                                       planned_at: 1.day.ago, approved_at: 1.day.ago, autopilot_started_at: 1.day.ago,
                                       autopilot_completed_at: Time.current, candidate_verified_at: Time.current)
    candidate = create(:agent_delivery_candidate, :verified_none_configured, workflow:, organization: org,
                        repository_full_name: "bussolabs/closeyourit-rails", head_sha: "a" * 40)
    workflow.update!(review_candidate: candidate)
    create(:agent_attempt, organization: org, workflow:, phase: "autopilot", status: :approved,
                           finished_at: Time.current, result: { "contract_version" => 2, "work_report" => {
                             "tests" => [ { "command" => "bin/rspec", "status" => "passed" } ]
                           } })
  end

  after { page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride") }

  %w[it en].each do |locale|
    it "attributes results and keeps the full revision readable in #{locale}" do
      account.update!(locale:)
      sign_in_as(account)
      [ 390, 1280 ].each do |width|
        page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width:, height: 950, deviceScaleFactor: 1, mobile: width == 390)
        visit root_path
        expect(page.evaluate_script("window.innerWidth")).to eq(width)
        expect(page).to have_css("[data-test='approvals-detail-candidate-sha']", text: "a" * 40)
        expect(page).to have_text(I18n.t("member.approvals.candidate.none_configured", locale:))
        expect(page).to have_css("[data-test='approvals-delivery-evidence']",
                                 text: I18n.t!("member.approvals.evidence.agent_only", locale:))
        expect(page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")).to be(true)
      end
    end
  end
end
