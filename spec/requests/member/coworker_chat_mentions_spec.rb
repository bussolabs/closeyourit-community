# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local Coworkers routing controls", type: :request do
  let(:password) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) { create(:account, password:, password_confirmation: password, locale: "it") }
  let!(:membership) { create(:membership, account:, organization:, role: :owner) }
  let(:organization) { create(:organization) }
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


  before do
    post login_path, params: { email: account.email, password: }
    connect_roles
  end

  def composer
    get member_coworker_chat_path(channel:)
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).at_css("[data-test='room-composer']")
  end

  def read_log
    Prosopite.finish
    Prosopite.scan
    post member_coworker_chat_path, params: { channel:, refresh: "1", read: "1" }
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).css("[data-test='room-receipt']")
  end

  def submit_to(form, mention)
    post member_coworker_chat_path, params: { channel:, input: "Review", token: form.at_css("input[name='token']")["value"],
                                            mention_token: mention }, headers: { "Accept" => "application/json" }
  end

  it "shows the lead in advance, offers explicit roles, and renders exactly one timed Mac receipt" do
    form = composer
    options = form.css("select[name='mention_token'] option")
    expect(options.find { |item| item["selected"] }.text).to include("Leader")
    expect(options.map(&:text).join).to include(I18n.t("member.coworker_chat.inform", locale: :it))
    chosen = options.find { |item| item.text.include?("Specialist") }
    submit_to(form, chosen["value"])
    expect(response).to have_http_status(:ok)
    event = Coworkers::RoomEvent.sole
    expect(event.recipient_id).to eq(@specialist.id)
    expect(read_log).to be_empty
    # A message written before colleagues could answer has only the receipt.
    Coworkers::Turn.sole.destroy!
    expect(read_log.sole.text).to include(I18n.t("member.coworker_chat.waiting", name: "Specialist", locale: :it))
    %w[arrive accept accept].each do |action|
      Prosopite.finish
      Prosopite.scan
      post "/cli/v1/coworkers/macs/#{device.id}/#{action}", params: { device_token: secret, **event.envelope }, headers:, as: :json
      expect(response).to have_http_status(:ok)
      row = read_log.sole
      if action == "arrive"
        expect(row.text).to include("Mac", "Specialist")
        expect(row.at_css("time")).to be_nil
      else
        expect(row.text).to include("Specialist", I18n.t("member.coworker_chat.receipt_only", locale: :it))
        expect(row.at_css("time")["datetime"]).to eq(event.reload.accepted_at.iso8601)
      end
    end
  end

  it "withdraws pending requests when the paired Mac is disconnected on the web" do
    submit_to(composer, "lead")
    expect(response).to have_http_status(:ok)
    pending = Coworkers::RoomEvent.sole
    delete member_coworker_mac_path(device), params: { confirm: "1" }
    expect(response).to have_http_status(:see_other)
    expect(pending.reload.withdrawn_at).to be_present
    expect(pending.accepted_at).to be_nil
  end

  it "shows a real observation once to the requester without presenting it as an AI response" do
    peer = create(:membership, organization:).account
    manage(:add_member, account_id: peer.id)
    form = composer
    expect(form.at_css("button[data-test='ask-mac']")).to be_present
    mention = form.css("select[name='mention_token'] option").find { |item| item.text.include?("Specialist") }["value"]
    params = { channel:, input: "", probe: "status_v1", token: form.at_css("input[name='token']")["value"], mention_token: mention }
    post member_coworker_chat_path, params:, headers: { "Accept" => "application/json" }
    expect(response).to have_http_status(:ok)
    event = Coworkers::RoomEvent.sole
    expect(event.action).to eq("status_v1")
    expect(event.recipient_id).to eq(@specialist.id)
    # The Mac observes after the event arrives: an earlier second would be refused.
    observed_at = nil
    %w[arrive accept accept].each do |action|
      Prosopite.finish
      Prosopite.scan
      observed_at ||= Time.current.utc.iso8601 if action == "accept"
      proof = action == "accept" ? { action: "status_v1", reply: "standing_by", observed_at: } : {}
      post "/cli/v1/coworkers/macs/#{device.id}/#{action}", params: { device_token: secret, **event.envelope, **proof },
                                                           headers:, as: :json
      expect(response).to have_http_status(:ok)
    end
    answer = read_log.sole
    expect(answer.text).to include("Specialist", I18n.t("member.coworker_chat.service_state.standing_by", locale: :it))
    expect(answer.text).not_to include(I18n.t("member.coworker_chat.receipt_only", locale: :it))
    expect(answer.at_css("time")["datetime"]).to eq(Time.iso8601(observed_at).in_time_zone.iso8601)
    peer_page = Coworkers::Rooms::History.call(account: peer, organization:, channel:, previews: true).value
    expect(peer_page.messages).to be_empty
    expect(peer_page.previews).to be_empty
    expect(peer_page.events).to be_empty
    manage(:disable, puck_id: @specialist.id, expected_version: team.reload.hierarchy_version)
    expect(read_log.sole.text).not_to include("Specialist", I18n.t("member.coworker_chat.service_state.standing_by", locale: :it))
  end

  it "offers local saving without inventing a default or forwarding a stale form" do
    form = composer
    role("Second root")
    submit_to(form, "lead")
    expect(response).to have_http_status(:not_found)
    Prosopite.finish
    Prosopite.scan
    current = composer
    expect(current.at_css("select[name='mention_token'] option[selected]").text).to include(I18n.t("member.coworker_chat.inform", locale: :it))
    submit_to(current, "inform")
    expect(response).to have_http_status(:ok)
    expect(Coworkers::RoomEvent.count).to be_zero
    expect(read_log.sole.text).to include(I18n.t("member.coworker_chat.inform", locale: :it))
  end
end
