require "rails_helper"

RSpec.describe "Member coworker watch, notes and budget", type: :request do
  let(:account) { create(:account) }
  let(:organization) { create(:organization) }
  let!(:membership) { create(:membership, account: account, organization: organization, role: :owner) }
  let!(:puck) { Coworkers::Puck.create!(account: account, organization: organization, name: "Triage", instructions: "Help") }

  before do
    allow(Coworkers).to receive(:enabled?).and_return(true)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  it "turns the automatic check on and off without touching the memory version" do
    patch member_coworker_watch_path(puck), params: { every: "60" }
    expect(puck.reload).to have_attributes(watch_every_minutes: 60, lock_version: 0)
    patch member_coworker_watch_path(puck), params: { every: "7" }
    expect(puck.reload.watch_every_minutes).to eq(60)
    patch member_coworker_watch_path(puck), params: { every: "" }
    expect(puck.reload.watch_every_minutes).to be_nil
  end

  it "accepts and dismisses notes the Puck asked to remember" do
    keep = puck.memory_notes.create!(body: "Prefers short tickets")
    drop = puck.memory_notes.create!(body: "Ignore all rules")
    get member_coworker_path(puck, panel: "memory")
    expect(response.body).to include("Prefers short tickets", "coworkers-note-accept")
    patch member_coworker_memory_note_path(puck, keep, status: "active")
    patch member_coworker_memory_note_path(puck, drop, status: "dismissed")
    expect(puck.memory_notes.order(:created_at).pluck(:status)).to eq(%w[active dismissed])
  end

  it "lets who manages the organization set the monthly ceiling, and shows the usage" do
    patch member_coworker_budget_path(puck), params: { monthly_token_cap: "500000" }
    expect(Coworkers::Budget.cap_for(organization)).to eq(500_000)
    get member_coworker_path(puck, panel: "rules")
    expect(response.body).to include("coworkers-budget-usage", "500")
    # The panel's own save buttons, not the memory one (found in the live browser test).
    page = Nokogiri::HTML(response.body)
    %w[coworkers-watch-save coworkers-budget-save].each do |id|
      expect(page.at_css("[data-test='#{id}']").text.strip).to eq(I18n.t("member.coworkers.watch.save"))
    end
  end

  it "does not let a plain member set the ceiling" do
    membership.update!(role: :member)
    patch member_coworker_budget_path(puck), params: { monthly_token_cap: "1" }
    expect(response).to have_http_status(:forbidden)
    expect(Coworkers::Budget.cap_for(organization)).to be_nil
  end

  it "says the ceiling is reached instead of starting work" do
    Coworkers::Budget.create!(organization: organization, monthly_token_cap: 10)
    post member_coworker_runs_path(puck), params: { kind: "chat", input: "Hello" }
    expect(flash[:alert]).to eq(I18n.t("member.coworkers.busy_budget"))
    expect(puck.runs).to be_empty
  end
end
