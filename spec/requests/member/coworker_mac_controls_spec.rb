# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local Mac assignment controls", type: :request do
  let(:organization) { create(:organization) }
  let(:passphrase) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) { create(:account, password: passphrase, password_confirmation: passphrase) }
  let(:project) { create(:project, organization:) }
  let!(:ticket) { create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true) }
  let(:puck) { Coworkers::Puck.create!(organization:, account:, name: "Reader", instructions: "Review") }
  let(:device) { Coworkers::MacPairing.new(account:, organization:, token: SecureRandom.hex(32)).pair(confirmed: true).value.device }
  let(:attempt) { SecureRandom.uuid }
  let(:work) do
    device
    author = puck.runs.create!(kind: "chat", status: "completed", input: "Private", account:,
                               scope: Coworkers::Scope.capture(account:, organization:, puck:))
    receipt = Coworkers::Assignments::Prepare.call(organization:, account:, run_id: author.id, ticket_id: ticket.id, check: "bundle_v1").value
    expect(Coworkers::Assignments::Approve.call(organization:, account:, receipt:)).to be_ok
    Coworkers::Assignment.where(ticket_id: ticket.id).sole
  end

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    host! "127.0.0.1"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  before do
    create(:membership, account:, organization:, role: :owner)
    post login_path, params: { email: account.email, password: passphrase }
  end

  def reserve
    expect(Coworkers::Assignments::Claim.call(organization:, account:, device:, ticket_id: ticket.id,
                                              proposal_id: work.proposal_id, version: work.version, attempt_id: attempt)).to be_ok
  end

  def request_stop(**fields)
    put member_coworker_mac_control_path(work), params: { confirm: "1", version: work.version, **fields }
  end

  it "links the paired Mac to an empty private list" do
    device
    get member_coworker_path(puck, panel: "rules")
    expect(response.body).to include(member_coworker_mac_controls_path)
    get member_coworker_mac_controls_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("mac-controls-empty")
    expect(response.headers["Cache-Control"]).to include("no-store")
  end

  it "requests a stop from the exact rendered attempt and waits for the Mac even after reloading" do
    reserve
    device.update!(last_seen_at: 20.minutes.ago)
    get member_coworker_mac_controls_path
    form = Nokogiri::HTML5(response.body).at_css("form[action='#{member_coworker_mac_control_path(work)}']")
    expect(form).to be_present
    fields = form.css("input").to_h { |input| [ input["name"], input["value"] ] }.except("_method")
    expect(fields).to include("version" => work.version.to_s, "attempt_id" => attempt, "confirm" => "1")
    put member_coworker_mac_control_path(work), params: fields
    expect(response).to have_http_status(:see_other)
    follow_redirect!
    expect(response.body).to include("mac-check-stop_requested")
    expect(response.body).not_to include("mac-check-stopped", "mac-stop-confirm")
    original_request = work.reload.stop_requested_at
    put member_coworker_mac_control_path(work), params: fields
    expect(response).to have_http_status(:see_other)
    expect(work.reload.stop_requested_at).to eq(original_request)
    expect(ticket.reload.execution_claim_id).to be_present
    expect(work.reload.stop_requested_at).to be_present
  end

  it "refuses unconfirmed, stale or substituted attempts" do
    reserve
    request_stop(confirm: "0", attempt_id: attempt)
    expect(response).to have_http_status(:unprocessable_content)
    request_stop(attempt_id: SecureRandom.uuid)
    expect(response).to have_http_status(:see_other)
    request_stop
    expect(response).to have_http_status(:see_other)
    request_stop(version: work.version + 1, attempt_id: attempt)
    expect(response).to have_http_status(:see_other)
    expect(work.reload.stop_requested_at).to be_nil
  end

  it "cancels a waiting check without inventing a running process" do
    request_stop
    expect(response).to have_http_status(:see_other)
    follow_redirect!
    expect(response.body).to include("mac-check-cancelled")
    expect(work.reload.status).to eq("cancelled")
  end

  it "never lists or stops another person's check, even for an admin" do
    reserve
    other = create(:account, password: passphrase, password_confirmation: passphrase)
    create(:membership, account: other, organization:, role: :admin)
    reset!
    host! "127.0.0.1"
    post login_path, params: { email: other.email, password: passphrase }
    get member_coworker_mac_controls_path
    expect(response.body).to include("mac-controls-empty")
    expect(response.body).not_to include(work.id, attempt)
    request_stop(attempt_id: attempt)
    expect(response).to have_http_status(:not_found)
    expect(work.reload.stop_requested_at).to be_nil
  end

  it "shows a revoked Mac as history and rejects stale commands after pairing a replacement" do
    reserve
    device.update!(revoked_at: Time.current)
    replacement = Coworkers::MacPairing.new(account:, organization:, token: SecureRandom.hex(32)).pair(confirmed: true).value.device
    get member_coworker_mac_controls_path
    region = Nokogiri::HTML5(response.body).at_css("[data-test='mac-controls']")
    expect(region.text).to include(device.id.first(8))
    expect(region.text).not_to include(replacement.id.first(8))
    expect(region.at_css("[data-test='mac-check-revoked']")).to be_present
    expect(region.at_css("form")).to be_nil
    request_stop(attempt_id: attempt)
    expect(response).to have_http_status(:not_found)
    expect(work.reload.stop_requested_at).to be_nil
  end

  it "keeps the stop request visible while the effect remains uncertain" do
    reserve
    work.update!(recovery_phase: "uncertain", stop_requested_at: Time.current)
    get member_coworker_mac_controls_path
    expect(response.body).to include("mac-check-review", "mac-check-stop_requested")
    expect(response.body).not_to include("mac-stop-confirm")
  end

  it "returns to the same page after a stop request" do
    reserve
    request_stop(page: "2", attempt_id: attempt)
    expect(response).to redirect_to(member_coworker_mac_controls_path(page: 2))
  end

  it "does not accept a non-loopback origin" do
    reserve
    host! "www.example.com"
    post login_path, params: { email: account.email, password: passphrase }
    get member_coworker_mac_controls_path
    expect(response).to have_http_status(:not_found)
    request_stop(attempt_id: attempt)
    expect(response).to have_http_status(:not_found)
    expect(work.reload.stop_requested_at).to be_nil
  end
end
