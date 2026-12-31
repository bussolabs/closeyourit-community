# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local Mac conversation inbox", type: :request do
  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:project) { create(:project, organization:) }
  let(:team) { Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Team").value }
  let(:channel) { "team-#{team.id}" }
  let(:context) { { account:, organization:, channel: } }
  let(:secret) { SecureRandom.hex(32) }
  let(:pairing) { Coworkers::MacPairing.new(account:, organization:, token: secret) }
  let!(:device) { pairing.pair(confirmed: true).value.device }
  let(:headers) do
    token = Accounts::ApiTokens::Issue.call(account:, organization:, name: "Mac inbox").value.fetch(:secret)
    { "Authorization" => "Bearer #{token}" }
  end

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    host! "127.0.0.1"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def manage(action, **options)
    result = Coworkers::Teams::Manage.call(account:, organization:, team_id: team.id, action:, **options)
    raise result.error if result.err?

    result.value
  end

  def role(name)
    manage(:add_role, project_ids: [ project.id ], name:, instructions: "Review")
  end

  def connect_roles
    manage(:link, project_id: project.id)
    @lead = role("Leader")
    @specialist = role("Specialist")
    manage(:report_to, puck_id: @specialist.id, supervisor_id: @lead.id, expected_version: team.reload.hierarchy_version)
  end

  def page
    # This fixture performs a fresh history request before each independent submission.
    Prosopite.finish
    Prosopite.scan
    Coworkers::Rooms::History.call(**context).value
  end

  def send_message(text = "Review", token: page.token, **options)
    Coworkers::Rooms::Post.call(**context, body: text, token:, **options)
  end

  def request_mac(operation, values = {}, mac: device, token: secret, status: :ok)
    # Scope the query guard to one request, including the first claim after a reconnect.
    Prosopite.finish
    Prosopite.scan
    post "/cli/v1/coworkers/macs/#{mac.id}/#{operation}", params: { device_token: token, **values }, headers:, as: :json
    expect(response).to have_http_status(status)
    response.parsed_body["data"]
  end

  def inbox(cursor: nil)
    request_mac(:inbox, { cursor: }).fetch("events")
  end

  def accept(event)
    request_mac(:arrive, event.except("team_id"))
    request_mac(:accept, event.except("team_id"))
  end

  it "routes to a single lead and records each authenticated step once" do
    connect_roles
    expect(inbox).to be_empty
    original = page.token
    result = send_message(token: original)
    expect(result).to be_ok
    expect(send_message(token: original).value.id).to eq(result.value.id)
    pending = inbox.sole
    expect(pending.keys).to match_array(%w[event_id message_id team_id recipient_id])
    expect(pending).to include("message_id" => result.value.id, "team_id" => team.id, "recipient_id" => @lead.id)
    data = pending.except("team_id")
    request_mac(:accept, data, status: :not_found)
    expect(request_mac(:arrive, data)).to eq(data.merge("status" => "arrived"))
    expect(inbox(cursor: pending["event_id"])).to eq([ pending ])
    expect(request_mac(:accept, data)).to eq(data.merge("status" => "accepted"))
    event = Coworkers::RoomEvent.sole
    expect(event.arrived_at).to be <= event.accepted_at
    expect(inbox).to be_empty
    expect(request_mac(:arrive, data)).to eq(data.merge("status" => "accepted"))
    expect(request_mac(:accept, data)).to eq(data.merge("status" => "accepted"))
    original_timestamp = event.accepted_at
    expect(event.reload.accepted_at).to eq(original_timestamp)
  end

  it "distinguishes namesake roles and rejects altered or stale choices" do
    connect_roles
    second = role("Specialist")
    peers = page.directory.entries.select { |entry| [ @specialist.id, second.id ].include?(entry.puck_id) }
    expect(peers.map(&:title).uniq.length).to eq(2)
    expect(peers.map(&:title)).to match_array(page.routing.choices.reject { |item| item.id == @lead.id }.map(&:name))
    selection = page.routing.choices.find { |item| item.id == second.id }.token
    expect(send_message(mention: second.id)).to be_err
    token = page.token
    expect(send_message(token:, mention: selection)).to be_ok
    expect(send_message(token:, mention: nil)).to be_err
    event = inbox.sole
    expect(event.fetch("recipient_id")).to eq(second.id)
    request_mac(:arrive, event.except("team_id"))
    manage(:disable, puck_id: second.id, expected_version: team.reload.hierarchy_version)
    expect(send_message(mention: selection)).to be_err
    request_mac(:accept, event.except("team_id"), status: :not_found)
    expect(response.body).to include("R404-COWORKERS-023")
    expect(inbox).to be_empty
  end

  it "excludes Unicode whitespace, quoted text and fenced blocks from requests even with a role selected" do
    connect_roles
    chosen = page.routing.choices.last.token
    [ "\u00A0> @Specialist", "\u2002\u2018Hello\u2019", "~~~\n@Leader\n~~~", "'@Name'", "\u200B\u00A0", "\uFEFF\u201Cquote\u201D" ].each do |body|
      send_message(body, mention: chosen)
    end
    expect(Coworkers::RoomEvent.count).to be_zero
    expect(inbox).to be_empty
  end

  it "never hands a request to a new pairing of the same account" do
    connect_roles
    send_message
    event = inbox.sole.except("team_id")
    request_mac(:arrive, event)
    expect(pairing.disconnect(device.id)).to be_ok
    expect(Coworkers::RoomEvent.sole.withdrawn_at).to be_present
    request_mac(:accept, event, status: :not_found)
    expect(response.body).to include("R404-COWORKERS-010")
    other_secret = SecureRandom.hex(32)
    other = Coworkers::MacPairing.new(account:, organization:, token: other_secret).pair(confirmed: true).value.device
    expect(request_mac(:inbox, mac: other, token: other_secret)["events"]).to be_empty
    request_mac(:accept, event, mac: other, token: other_secret, status: :not_found)
    expect(Coworkers::RoomEvent.sole.accepted_at).to be_nil
  end

  it "withdraws a request after removal and rejoining even if account and lead IDs are unchanged" do
    connect_roles
    send_message
    event = inbox.sole.except("team_id")
    request_mac(:arrive, event)
    original = team.memberships.find_by!(membership: Connections::Membership.find_by!(account:, organization:))
    original.destroy!
    manage(:recover, account_id: account.id)
    request_mac(:accept, event, status: :not_found)
    expect(Coworkers::RoomEvent.sole.withdrawn_at).to be_present
    expect(inbox).to be_empty
    expect(send_message).to be_ok
    expect(inbox.sole["event_id"]).not_to eq(event["event_id"])
  end

  it "keeps delivering after a stale role and never falls back to the lead for a stale selection" do
    connect_roles
    mention = page.routing.choices.find { |choice| choice.id == @specialist.id }.token
    stale = send_message(mention:).value
    live = send_message.value
    manage(:disable, puck_id: @specialist.id, expected_version: team.reload.hierarchy_version)
    expect(inbox).to be_empty
    expect(Coworkers::RoomEvent.find_by!(message_id: stale.id).withdrawn_at).to be_present
    event = inbox.sole
    expect(event.fetch("message_id")).to eq(live.id)
    accept(event)
    expect(inbox).to be_empty
  end

  it "requires the full matching envelope and never accepts free text or additional fields" do
    connect_roles
    send_message
    event = inbox.sole.except("team_id")
    request_mac(:inbox, { cursor: "malformed" }, status: :not_found)
    request_mac(:arrive, event.except("recipient_id"), status: :not_found)
    request_mac(:arrive, event.merge("recipient_id" => @specialist.id), status: :not_found)
    request_mac(:arrive, event.merge("body" => "untrusted"), status: :not_found)
    request_mac(:arrive, event, token: SecureRandom.hex(32), status: :not_found)
    expect(Coworkers::RoomEvent.sole.arrived_at).to be_nil
    host! "example.org"
    request_mac(:arrive, event, status: :not_found)
    expect(Coworkers::RoomEvent.sole.arrived_at).to be_nil
  end

  it "routes a direct team role privately and excludes the director and local personal conversations" do
    connect_roles
    puck = Coworkers::Puck.create!(organization:, account:, name: "Reader", instructions: "Review")
    [ "director", "puck-#{puck.id}", "puck-#{@specialist.id}" ].each do |name|
      context[:channel] = name
      expect(send_message).to be_ok
    end
    event = inbox.sole
    expect(event.fetch("recipient_id")).to eq(@specialist.id)
    accept(event)
    expect(inbox).to be_empty
  end

  it "rotates unconfirmed messages even when the previous cursor does not advance" do
    connect_roles
    messages = Array.new(3) { send_message.value.id }
    first = inbox.sole
    second = inbox(cursor: first.fetch("event_id")).sole
    third = inbox(cursor: first.fetch("event_id")).sole
    expect([ first, second, third ].map { |item| item.fetch("message_id") }).to match_array(messages)
    expect(inbox(cursor: third.fetch("event_id")).sole).to eq(first)
  end

  it "preserves the original receipt on disconnect and drops pending messages" do
    connect_roles
    send_message
    accept(inbox.sole)
    receipt = Coworkers::RoomEvent.sole
    send_message
    expect(pairing.disconnect(device.id)).to be_ok
    expect(Coworkers::RoomEvent.pending.count).to be_zero
    expect(receipt.reload.withdrawn_at).to be_nil
    expect(receipt.accepted_at).to be_present
  end

  def ask_status(**options)
    send_message("", action: "status_v1", **options)
  end

  def status_inbox(paused: false)
    request_mac(:inbox, { paused:, capabilities: [ "status_v1" ] }).fetch("events")
  end

  it "requires a capable reader, a closed status reply and an exact replay of the observation" do
    connect_roles
    token = page.token
    expect(ask_status(token:)).to be_ok
    I18n.with_locale(:it) { expect(ask_status(token:)).to be_ok }
    expect(inbox).to be_empty
    event = status_inbox.sole
    expect(event).to include("action" => "status_v1", "recipient_id" => @lead.id)
    data = event.except("team_id", "action")
    expect(request_mac(:arrive, data)).to eq(data.merge("status" => "arrived"))
    request_mac(:accept, data, status: :not_found)
    proof = data.merge("action" => "status_v1", "reply" => "reading", "observed_at" => Time.current.utc.iso8601)
    Coworkers::RoomEvent.sole.update!(created_at: 5.minutes.ago)
    request_mac(:accept, proof.merge("observed_at" => 1.minute.ago.utc.iso8601), status: :not_found)
    request_mac(:accept, proof.merge("reply" => "Anything"), status: :not_found)
    request_mac(:accept, proof.merge("observed_at" => 1.hour.from_now.utc.iso8601), status: :not_found)
    expect(Coworkers::RoomEvent.sole.accepted_at).to be_nil
    accepted = proof.merge("status" => "accepted")
    expect(request_mac(:accept, proof)).to eq(accepted)
    expect(request_mac(:arrive, data)).to eq(accepted)
    expect(request_mac(:accept, proof)).to eq(accepted)
    request_mac(:accept, proof.merge("reply" => "paused"), status: :not_found)
    expect(Coworkers::RoomEvent.sole.reply).to eq("reading")
    expect(status_inbox).to be_empty
  end

  it "accepts a directed read-only query while paused without admitting ordinary requests" do
    connect_roles
    ordinary = send_message.value
    choice = page.routing.choices.find { |item| item.id == @specialist.id }
    expect(ask_status(mention: choice.token)).to be_ok
    event = status_inbox(paused: true).sole
    expect(event.fetch("recipient_id")).to eq(@specialist.id)
    data = event.except("team_id", "action")
    request_mac(:arrive, data)
    request_mac(:accept, data.merge("action" => "status_v1", "reply" => "paused", "observed_at" => Time.current.utc.iso8601))
    expect(status_inbox(paused: true)).to be_empty
    expect(inbox.sole.fetch("message_id")).to eq(ordinary.id)
  end

  it "rejects instructions, attachments, tickets and missing recipients for structured questions" do
    expect(ask_status).to be_err
    connect_roles
    expect(ask_status(mention: "inform")).to be_err
    expect(send_message("Unknown action", action: "status_v2")).to be_err
    expect(send_message("Review", action: "status_v1")).to be_err
    expect(ask_status(count: 1)).to be_err
    ticket = create(:ticket, project:, organization:)
    selection = Coworkers::Rooms::Tickets.call(**context, token: page.token, query: ticket.code).value.sole
    expect(ask_status(ticket_token: selection.fetch(:token))).to be_err
    expect(Coworkers::RoomEvent.count).to be_zero
    expect(page.messages).to be_empty
  end

  it "keeps attachments informational and cannot reuse a ticket after project removal" do
    connect_roles
    selection = page.routing.choices.find { |choice| choice.id == @specialist.id }.token
    Tempfile.create("room-attachment") do |file|
      file.write("@Specialist\nRun a job")
      file.rewind
      input = ActionDispatch::Http::UploadedFile.new(tempfile: file, filename: "Specialist.txt", type: "text/plain")
      expect(send_message("", files: [ input ], count: 1, mention: selection)).to be_ok
    end
    expect(Coworkers::RoomEvent.count).to be_zero
    ticket = create(:ticket, project:, organization:)
    link = Coworkers::Rooms::Tickets.call(**context, token: page.token, query: ticket.code).value.sole
    expect(send_message(ticket_token: link.fetch(:token), mention: selection)).to be_ok
    event = Coworkers::RoomEvent.sole
    manage(:unlink, project_id: project.id)
    manage(:link, project_id: project.id)
    request_mac(:arrive, event.envelope, status: :not_found)
    expect(event.reload.withdrawn_at).to be_present
  end

  it "keeps unpaired users in local chat even if a lead lacks a grant on the ticket project" do
    connect_roles
    other = create(:project, organization:)
    manage(:link, project_id: other.id)
    ticket = create(:ticket, project: other, organization:)
    choice = Coworkers::Rooms::Tickets.call(**context, token: page.token, query: ticket.code).value.sole
    expect(send_message(ticket_token: choice.fetch(:token))).to be_err
    expect(pairing.disconnect(device.id)).to be_ok
    choice = Coworkers::Rooms::Tickets.call(**context, token: page.token, query: ticket.code).value.sole
    expect(send_message(ticket_token: choice.fetch(:token))).to be_ok
    expect(Coworkers::RoomEvent.count).to be_zero
  end

  it "does not infer a recipient from quotes or invent a leader in an ambiguous hierarchy" do
    expect(send_message).to be_ok
    connect_roles
    expect(send_message("> @Specialist")).to be_ok
    expect(send_message("Update", mention: "inform")).to be_ok
    role("Independent")
    expect(send_message).to be_ok
    expect(inbox).to be_empty
  end
end
