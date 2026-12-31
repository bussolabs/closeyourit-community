# frozen_string_literal: true

require "rails_helper"
require_relative "../../services/coworkers/plans/examples"

RSpec.describe "Local plan review", type: :request do
  include_context "local plan operator"

  before do
    host! "127.0.0.1"
    post login_path, params: { email: account.email, password: }
  end

  def next_page
    Prosopite.finish
    Prosopite.scan
    get member_coworker_plans_path
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML5(response.body)
  end

  def submit(plan, decision: "approve")
    Prosopite.finish
    Prosopite.scan
    post decide_member_coworker_plans_path, params: { decision:, selected: [ plan.fetch("id") ], device_id: device.id,
                                                     versions: { plan["id"] => plan.slice("version", "digest") } }
    expect(response).to have_http_status(:see_other)
  end

  it "prepares from a visible completed conversation, shows all limits and permits one explicit decision" do
    expect(next_page.at_css("option[value='#{run.id}']")).to be_present
    post member_coworker_plans_path, params: { run_id: run.id, ticket_code: ticket.code, device_id: device.id, check: "bundle_v1" }
    expect(response).to have_http_status(:see_other)
    plan = branch.snapshot
    html = next_page
    expect(html.at_css("input[value='#{plan['digest']}']")).to be_present
    expect(html.text).to include(ticket.code, ticket.title, "Contents", puck.name, project.name)
    expect(html.text).not_to include(run.input)
    expect(response.headers["Cache-Control"]).to include("no-store")
    submit(plan)
    expect(assignment.status).to eq("waiting")
    expect(decide(plan, source: "mac")).to be_err
    expect(next_page.text).to include(ticket.code)
    submit(plan, decision: "revoke")
    expect(assignment.status).to eq("cancelled")
  end

  it "shows the file list and an execution block without granting writes" do
    post member_coworker_plans_path, params: { run_id: run.id, ticket_code: ticket.code, device_id: device.id,
                                             check: "files_v1", folder_value: "docs", writes_value: "docs/guide.md\r\ndocs/faq.md" }
    expect(response).to have_http_status(:see_other)
    html = next_page
    expect(html.at_css("[data-test='plan-writes']")).to be_present
    expect(html.text).to include("docs/guide.md", "docs/faq.md")
    expect(Coworkers::Assignment.where(ticket_id: ticket.id)).to be_empty
  end

  def send_form(path, **params)
    Prosopite.finish
    Prosopite.scan
    post path, params:
  end

  it "refuses malformed forms without preparing or deciding anything" do
    base = { run_id: run.id, ticket_code: ticket.code, device_id: device.id, check: "bundle_v1" }
    [ { ticket_code: nil }, { ticket_code: "A" * 101 }, { writes_value: [ "a" ] }, { folder_value: { a: 1 } }, { ticket_code: "NONE-1" },
      { check: "publish" } ].each do |change|
      send_form(member_coworker_plans_path, **base, **change)
      expect(flash[:alert]).to eq(I18n.t("member.coworker_plans.invalid"))
    end
    expect(Coworkers::PlanBranch.where(ticket_id: ticket.id)).to be_empty
    plan = prepare.value
    row = plan.slice("version", "digest")
    [ { selected: "x" }, { selected: [ plan["id"] ] }, { selected: [ plan["id"] ], versions: { plan["id"] => "1" } },
      { selected: [ plan["id"] ], versions: { plan["id"] => row.merge("version" => "0") } } ].each do |form|
      send_form(decide_member_coworker_plans_path, decision: "approve", device_id: device.id, **form)
      expect(flash[:alert]).to eq(I18n.t("member.coworker_plans.invalid"))
    end
    expect(branch.status).to eq("pending")
  end

  it "reports a plan that is no longer current and hides another device" do
    plan = prepare.value
    submit(plan)
    submit(plan)
    expect(flash[:alert]).to eq(I18n.t("member.coworker_plans.stale"))
    send_form(decide_member_coworker_plans_path, decision: "revoke", device_id: SecureRandom.uuid, selected: [ plan["id"] ],
                                                 versions: { plan["id"] => plan.slice("version", "digest") })
    expect(response).to have_http_status(:not_found)
    %w[delegation_id event_id].each do |key|
      Prosopite.finish
      Prosopite.scan
      get member_coworker_plans_path(key => SecureRandom.uuid)
      expect(response).to have_http_status(:not_found)
    end
  end

  it "keeps the page private on remote access or device revocation" do
    prepare
    device.update!(revoked_at: Time.current)
    expect(next_page.text).not_to include(ticket.code)
    get member_coworker_plans_path, env: { "REMOTE_ADDR" => "203.0.113.1" }
    expect(response).to have_http_status(:not_found)
  end
end
