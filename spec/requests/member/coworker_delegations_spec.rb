# frozen_string_literal: true

require "rails_helper"
require_relative "../../services/coworkers/delegations/examples"

RSpec.describe "Authorized team handoffs", type: :request do
  include_context "approved team handoff"

  before do
    host! "127.0.0.1"
    post login_path, params: { email: account.email, password: }
  end

  def step
    Prosopite.finish
    Prosopite.scan
    yield
  end

  def page(path)
    step { get path }
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML5(response.body)
  end

  def thread_page = page(member_coworker_chat_path(channel:))

  it "does not silently replace malformed handoff identifiers with an ordinary plan" do
    expect(prepare(event_id: false, specialist_id: false)).to be_err
    expect(Coworkers::PlanBranch.where(ticket_id: ticket.id)).to be_empty
  end

  it "returns a private not found after device revocation" do
    step { approve_handoff }
    step { expect(offers.size).to eq(1) }
    step { expect(dispatch(:claim)).to be_ok }
    path = member_coworker_plans_path(delegation_id: delegation.id)
    expect(page(path).at_css("[data-test='delegation-brief']")).to be_present
    expect(response.headers["Cache-Control"]).to include("no-store")
    device.update!(revoked_at: Time.current)
    step { get path }
    expect(response).to have_http_status(:not_found)
    expect(response.headers["Cache-Control"]).to include("no-store")
  end

  it "requires a decision, then returns one structured proof to the authorized author in the original thread" do
    handoff_event
    # The person no longer prepares or authorizes work from the site (CYRA-1510).
    expect(thread_page.css("a[href^='#{member_coworker_plans_path}']")).to be_empty
    step { get member_coworker_plans_path }
    expect(response).to have_http_status(:not_found)
    expect(offers).to be_empty
    step { approve_handoff }
    expect(offers.size).to eq(1)
    step { expect(dispatch(:claim)).to be_ok }
    knowledge = thread_page.at_css("[data-test='delegation-knowledge']")
    expect(knowledge).to be_present
    expect(page(knowledge["href"]).at_css("[data-test='delegation-brief']")).to be_present
    assignment.events.where(kind: "reserved").update_all(created_at: Agents::Leases::Clock.current - 16.seconds)
    step { expect(dispatch(:renew)).to be_ok }
    step { expect(dispatch(:deliver, outcome: "passed")).to be_ok }
    html = thread_page
    expect(html.css("[data-test='delegation-proof']").sole.text).to include(specialist.name, leader.name, attempt.first(8))
    expect(html.css("[data-test='delegation-knowledge']")).to be_empty
    expect(thread_page.css("[data-test='delegation-proof']").size).to eq(1)
    expect(Coworkers::RoomEvent.where(message_id: handoff_event.message_id).count).to eq(1)
    command(:revoke, puck_id: specialist.id, project_id: project.id)
    expect(thread_page.css("[data-test='delegation-proof']")).to be_empty
    step { expect(dispatch(:deliver, outcome: "passed")).to be_err }
    step { expect(dispatch(:recover, phase: "after_effect")).to be_err }
  end

  it "hides all stale routes after the operator loses a grant" do
    handoff_plan
    command(:revoke, puck_id: specialist.id, project_id: project.id)
    expect(Coworkers::Plans::List.call(**operator).value[:plans]).to be_empty
    expect(decide(handoff_plan)).to be_err
  end
end
