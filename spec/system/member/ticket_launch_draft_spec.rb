# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Ticket launch draft", :js, type: :system do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let!(:repository) { create(:github_repository, project:) }
  let(:ticket) { create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true) }
  let(:editor) { create(:account).tap { |account| create(:membership, :owner, account:, organization:) } }

  after { page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride") }

  %w[en it].product([ 390, 1400 ]).each do |locale, width|
    it "saves and confirms the note in #{locale} at #{width}px" do
      editor.update!(locale:)
      sign_in_as(editor)
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width:, height: 950, deviceScaleFactor: 1, mobile: width == 390)
      visit member_ticket_path(ticket)
      expect(page.evaluate_script("window.innerWidth")).to eq(width)
      click_on_test "launch-draft-start"
      expect_test "launch-draft-note"
      expect(find('[data-test="launch-draft-note"]').value).to include(ticket.title)
      expect(page.evaluate_script("document.querySelector('#launch-draft').scrollWidth <= document.querySelector('#launch-draft').clientWidth")).to be(true)
      revision = find('#launch-draft input[name=revision]', visible: :all, match: :first).value
      fill_test "launch-draft-note", with: "Read this note"
      click_on_test "launch-draft-save"
      expect(page).to have_no_css("#launch-draft input[value='#{revision}']", visible: :all)
      expect(page).to have_text(I18n.t("member.tickets.launch_draft.saved", locale:))
      expect(find('[data-test="launch-draft-note"]').value).to eq("Read this note")
      click_on_test "launch-draft-refresh"
      expect_test "launch-draft-replace-confirm"
      find("[data-test='launch-draft-replace-confirm']").send_keys(:escape)
      expect(page).to have_no_css("[data-test='launch-draft-replace-confirm']")
      click_on_test "launch-draft-confirm"
      expect(page).to have_text(I18n.t("member.tickets.launch_draft.confirmed", locale:))
      expect(page).to have_no_css('[data-test="launch-draft-note"]')
      expect(ticket.reload.agent_workflow.launch_draft).to include("state" => "confirmed", "text" => "Read this note")
    end
  end
end
