# frozen_string_literal: true

require "rails_helper"

# Turbo drops a form answer that is not a redirect: the site had approved, while the page stayed as it was.
# Only a real browser shows it (CYFL-33).
RSpec.describe "Authorizing a device in the browser", :js, type: :system do
  let(:account) { create(:account) }
  let!(:grant) { create(:device_grant, user_code: "WDJB-MZHN") }

  before do
    create(:membership, account:, organization: create(:organization), role: :owner)
    sign_in_as(account)
    visit cli_authorize_path(user_code: grant.user_code)
  end

  it "says that the device is authorized" do
    find("[data-test='cli-authorize-approve']").click
    expect(page).to have_css("[data-test='cli-authorize-approved']")
    expect(grant.reload).to be_approved
  end

  it "says that the device is refused" do
    find("[data-test='cli-authorize-deny']").click
    expect(page).to have_css("[data-test='cli-authorize-denied']")
    expect(grant.reload).to be_denied
  end
end
