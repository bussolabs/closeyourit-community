# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Coworker chat storage", type: :request do
  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:peer) { create(:membership, organization:).account }
  let(:team) { manage(:create, name: "Team") }
  let(:channel) { "team-#{team.id}" }
  let(:path) { "/cli/v1/coworkers/chats" }
  let(:headers) { session_for(account) }

  around do |example|
    keys = %w[COWORKERS_ENABLED COWORKERS_CHAT_STORAGE_ENABLED COWORKERS_CHAT_STORAGE_ACCOUNT_IDS COWORKERS_CHAT_STORAGE_ORGANIZATION_ID]
    saved = keys.to_h { |key| [ key, ENV[key] ] }
    ENV["COWORKERS_ENABLED"] = "false"
    host! "www.example.com"
    https!
    example.run
  ensure
    saved.each { |key, value| ENV[key] = value }
  end

  before do
    ENV["COWORKERS_CHAT_STORAGE_ENABLED"] = "true"
    ENV["COWORKERS_CHAT_STORAGE_ACCOUNT_IDS"] = account.id
    ENV["COWORKERS_CHAT_STORAGE_ORGANIZATION_ID"] = organization.id
  end

  def session_for(person)
    session = Accounts::ApiTokens::Issue.call(account: person, organization:, name: "Chat")
    { "Authorization" => "Bearer #{session.value.fetch(:secret)}" }
  end

  def manage(action, **options)
    options[:team_id] = team.id unless action == :create
    Coworkers::Teams::Manage.call(account:, organization:, action:, **options).value
  end

  def data = response.parsed_body.fetch("data")

  def next_request
    Prosopite.finish
    Prosopite.scan
  end

  def history(room, auth: headers, **options)
    next_request
    get "#{path}/#{room}", params: options, headers: auth
    expect(response).to have_http_status(:ok)
    data
  end

  # Send a real multipart body, including text-only messages.
  def send_message(room, token, text: "Review", files: [], auth: headers, **extras)
    next_request
    fields = { input: text, input_count: files.size.to_s, token: }.merge(extras)
    boundary = SecureRandom.hex(16)
    parts = fields.map { |key, value| "Content-Disposition: form-data; name=\"#{key}\"\r\n\r\n#{value}" }
    parts.concat(files.map do |bytes|
      "Content-Disposition: form-data; name=\"input_files[]\"; filename=\"note.txt\"\r\nContent-Type: text/plain\r\n\r\n#{bytes}"
    end)
    body = parts.map { |part| "--#{boundary}\r\n#{part}\r\n" }.join + "--#{boundary}--\r\n"
    post "#{path}/#{room}", params: body, headers: auth.merge("Content-Type" => "multipart/form-data; boundary=#{boundary}")
  end

  it "requires HTTPS, an enabled archive, the allowed organization and a human bearer" do
    get path, as: :json
    expect(response).to have_http_status(:unauthorized)
    https! false
    get path, headers:, as: :json
    expect(response).to have_http_status(:not_found)
    https!
    %w[COWORKERS_CHAT_STORAGE_ENABLED COWORKERS_CHAT_STORAGE_ORGANIZATION_ID COWORKERS_CHAT_STORAGE_ACCOUNT_IDS].each do |key|
      next_request
      previous = ENV.delete(key)
      get path, headers:, as: :json
      expect(response).to have_http_status(:not_found)
      expect(response.headers["Cache-Control"]).to include("no-store")
      ENV[key] = previous
    end
  end

  it "excludes service accounts and external customers even on the allowlist" do
    [ create(:membership, organization:, role: :customer), create(:membership, organization:, account: create(:account, :service)) ].each do |member|
      next_request
      ENV["COWORKERS_CHAT_STORAGE_ACCOUNT_IDS"] = member.account_id
      get path, headers: session_for(member.account), as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  it "lists the pinned director and only the available teams and roles with the runtime off" do
    project = create(:project, organization:)
    manage(:link, project_id: project.id)
    role = manage(:add_role, project_ids: [ project.id ], name: "Reader", instructions: "Review")
    expect(Coworkers::Rooms::Directory.new(account:, organization:).entries).to be_empty
    next_request
    get path, headers:, as: :json
    expect(response).to have_http_status(:ok)
    expect(data).to include("account_id" => account.id, "organization_id" => organization.id, "organization_name" => organization.name)
    expect(data.fetch("rooms")).to contain_exactly(
      include("channel" => "director", "kind" => "director", "favorite" => true),
      include("channel" => channel, "title" => team.name, "kind" => "team", "favorite" => false),
      include("channel" => "puck-#{role.id}", "title" => role.name, "kind" => "puck", "team_name" => team.name)
    )
  end

  it "stores a private director message once, rejects changed retries and isolates other people" do
    token = history("director").fetch("token")
    expect do
      send_message("director", token)
      expect(response).to have_http_status(:created)
      first = data
      send_message("director", token)
      expect(data).to eq(first)
      send_message("director", token, text: "Changed")
      expect(response).to have_http_status(:not_found)
    end.to change(Chat::Message, :count).by(1)
    message = history("director").fetch("messages").sole
    expect(message).to include("id" => Chat::Message.sole.id, "body" => "Review", "mine" => true, "author" => account.name, "files" => [])
    expect(Time.iso8601(message.fetch("created_at"))).to be_utc
    ENV["COWORKERS_CHAT_STORAGE_ACCOUNT_IDS"] = peer.id
    expect(history("director", auth: session_for(peer)).fetch("messages")).to be_empty
  end

  it "keeps cloud posts informational even with a paired computer and rejects action fields and web tokens" do
    ENV["COWORKERS_ENABLED"] = "true"
    project = create(:project, organization:)
    manage(:link, project_id: project.id)
    manage(:add_role, project_ids: [ project.id ], name: "Reader", instructions: "Review")
    device = Coworkers::MacPairing.new(account:, organization:, token: SecureRandom.hex(32)).pair(confirmed: true)
    expect(device).to be_ok
    local = Coworkers::Rooms::History.call(account:, organization:, channel:).value
    expect(local.routing.lead).to be_present
    token = history(channel).fetch("token")
    expect do
      send_message(channel, local.token)
      expect(response).to have_http_status(:not_found)
      send_message(channel, token, mention: "lead")
      expect(response).to have_http_status(:unprocessable_content)
      send_message(channel, token, probe: "status_v1")
      expect(response).to have_http_status(:unprocessable_content)
      send_message(channel, token, text: "@Reader please start a job")
      expect(response).to have_http_status(:created)
      expect(data).to eq("id" => Chat::Message.sole.id, "channel" => channel)
    end.not_to change(Coworkers::RoomEvent, :count)
    expect(Coworkers::Rooms::Post.call(account:, organization:, channel:, token:, body: "Review")).to be_err
  end

  it "requires a current audience and blocks access immediately after team membership removal" do
    original = history(channel).fetch("token")
    manage(:add_member, account_id: peer.id)
    send_message(channel, original)
    expect(response).to have_http_status(:not_found)
    ENV["COWORKERS_CHAT_STORAGE_ACCOUNT_IDS"] = [ account.id, peer.id ].join(",")
    other = session_for(peer)
    page = history(channel, auth: other)
    expect(page.fetch("recipients")).to match_array([ account.name, peer.name ])
    send_message(channel, history(channel).fetch("token"), text: "", files: [ "A note" ])
    expect(response).to have_http_status(:created)
    message = history(channel, auth: other).fetch("messages").sole
    expect(message).to include("mine" => false, "body" => nil)
    file = message.fetch("files").sole
    expect(file).to include("name" => "note.txt", "size" => 6)
    url = "#{path}/#{channel}/files/#{file.fetch('id')}"
    get url, headers: other
    expect(response.body).to eq("A note")
    expect(response.headers["Content-Disposition"]).to start_with("attachment")
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.headers["X-Content-Type-Options"]).to eq("nosniff")
    expect(response.headers["Content-Security-Policy"]).to include("sandbox")
    manage(:remove_member, account_id: peer.id)
    get url, headers: other
    expect(response).to have_http_status(:not_found)
    get "#{path}/#{channel}", headers: other
    expect(response).to have_http_status(:not_found)
    send_message(channel, page.fetch("token"), auth: other)
    expect(response).to have_http_status(:not_found)
  end

  it "rejects incomplete or active attachments and rolls back every file" do
    token = history("director").fetch("token")
    expect do
      send_message("director", token, input_count: "1")
      expect(response).to have_http_status(:unprocessable_content)
      send_message("director", token, files: [ "A note", "<script>active</script>" ])
      expect(response).to have_http_status(:unprocessable_content)
    end.not_to change(Chat::Message, :count)
    expect(Coworkers::RoomFile.count).to eq(0)
  end

  it "sets a personal favorite using only an explicit boolean and keeps the director pinned" do
    token = history(channel).fetch("token")
    put "#{path}/#{channel}/favorite", params: { token:, selected: "true" }, headers:, as: :json
    expect(response).to have_http_status(:unprocessable_content)
    put "#{path}/#{channel}/favorite", params: { token:, selected: true }, headers:, as: :json
    expect(response).to have_http_status(:no_content)
    get path, headers:, as: :json
    expect(data.fetch("rooms").last).to include("channel" => channel, "favorite" => true)
    put "#{path}/director/favorite", params: { token: history("director").fetch("token"), selected: false }, headers:, as: :json
    expect(response).to have_http_status(:not_found)
  end

  it "hides teams with any unapproved member and rejects stale links and receipts, keeping the director" do
    manage(:add_member, account_id: peer.id)
    ENV["COWORKERS_CHAT_STORAGE_ACCOUNT_IDS"] = [ peer.id, account.id ].join(",")
    send_message(channel, history(channel).fetch("token"), files: [ "Shared" ])
    expect(response).to have_http_status(:created)
    message = history(channel).fetch("messages").sole
    file_id = message.fetch("files").sole.fetch("id")
    other = session_for(peer)
    get "#{path}/#{channel}", params: { receipt: message.fetch("id") }, headers: other
    expect(response).to have_http_status(:not_found)
    ENV["COWORKERS_CHAT_STORAGE_ACCOUNT_IDS"] = account.id
    next_request
    get path, headers: headers
    expect(data.fetch("rooms").sole.fetch("channel")).to eq("director")
    get "#{path}/#{channel}/files/#{file_id}", headers: headers
    expect(response).to have_http_status(:not_found)
    get "#{path}/#{channel}", headers: headers
    expect(response).to have_http_status(:not_found)
    get "#{path}/director", headers: other
    expect(response).to have_http_status(:not_found)
    expect(history("director").fetch("messages")).to be_empty
  end

  it "paginates without gaps and verifies an older receipt in the same room only" do
    # Prepare a second page through the same shared web service, not by inserting unverified records.
    ENV["COWORKERS_ENABLED"] = "true"
    send_message("director", history("director").fetch("token"), text: "First")
    first = data.fetch("id")
    local = { account:, organization:, channel: "director" }
    allow_n_plus_one do
      audience = Coworkers::Rooms::History.call(**local).value
      30.times do |index|
        result = Coworkers::Rooms::Post.call(**local, token: audience.token, body: "Message #{index}")
        expect(result).to be_ok
        audience = Coworkers::Rooms::History.call(**local).value
      end
    end
    page = history("director")
    expect(page.fetch("messages").map { |message| message.fetch("body") }).to eq(30.times.map { |i| "Message #{i}" })
    earlier = history("director", before: page.fetch("before"))
    receipt = history("director", receipt: first)
    expect(receipt.fetch("messages")).to eq(earlier.fetch("messages"))
    expect(receipt.fetch("messages").sole.fetch("id")).to eq(first)
    expect(receipt.fetch("before")).to be_nil
    get "#{path}/director", params: { before: first, receipt: first }, headers: headers
    expect(response).to have_http_status(:unprocessable_content)
    get "#{path}/#{channel}", params: { receipt: first }, headers: headers
    expect(response).to have_http_status(:not_found)
  end

  it "filters upload data and refuses a retry that changes the bytes under the same name" do
    token = history("director").fetch("token")
    2.times do
      send_message("director", token, files: [ "First" ])
      expect(response).to have_http_status(:created)
      expect(request.filtered_parameters).to include("token" => "[FILTERED]", "input" => "[FILTERED]", "input_files" => "[FILTERED]")
    end
    send_message("director", token, files: [ "Other" ])
    expect(response).to have_http_status(:not_found)
    expect(Coworkers::RoomFile.sole.payload).to eq("First")
  end

  it "rejects expired form tokens and revoked CLI sessions without persisting any content" do
    token = history("director").fetch("token")
    travel 8.hours + 1.second do
      send_message("director", token)
      expect(response).to have_http_status(:not_found)
    end
    token = history("director").fetch("token")
    account.api_tokens.sole.update!(revoked_at: Time.current)
    send_message("director", token)
    expect(response).to have_http_status(:unauthorized)
    expect(Chat::Message.count).to eq(0)
  end

  it "keeps historical messages readable after the author leaves and the account is removed" do
    manage(:add_member, account_id: peer.id)
    ENV["COWORKERS_CHAT_STORAGE_ACCOUNT_IDS"] = [ peer.id, account.id ].join(",")
    other = session_for(peer)
    send_message(channel, history(channel, auth: other).fetch("token"), auth: other)
    expect(response).to have_http_status(:created)
    manage(:remove_member, account_id: peer.id)
    peer.destroy!
    expect(history(channel).fetch("messages").sole.fetch("author")).to eq(I18n.t("member.coworker_chat.former"))
  end

  it "presents single-line human labels and filenames also for older web messages" do
    ENV["COWORKERS_ENABLED"] = "true"
    account.update!(name: "Example\u2028Person")
    actor = { account:, organization:, channel: "director" }
    file = ActionDispatch::Http::UploadedFile.new(tempfile: StringIO.new("Plain"), filename: "note\u2028today.txt", type: "text/plain")
    form_token = Coworkers::Rooms::History.call(**actor).value.token
    expect(Coworkers::Rooms::Post.call(**actor, token: form_token, files: [ file ], count: 1)).to be_ok
    page = history("director")
    expect(page.fetch("recipients")).to eq([ "Example Person" ])
    expect(page.fetch("messages").sole.fetch("files").sole.fetch("name")).to eq("note today.txt")
  end

  it "returns only the visible code of a ticket-only web post until the team link is revoked" do
    ENV["COWORKERS_ENABLED"] = "true"
    project = create(:project, organization:)
    ticket = create(:ticket, project:, organization:)
    manage(:link, project_id: project.id)
    actor = { account:, organization:, channel: }
    token = Coworkers::Rooms::History.call(**actor).value.token
    selection = Coworkers::Rooms::Tickets.call(**actor, token:, query: ticket.code).value.sole.fetch(:token)
    expect(Coworkers::Rooms::Post.call(**actor, token:, ticket_token: selection)).to be_ok
    expect(history(channel).fetch("messages").sole.fetch("body")).to eq(ticket.code)
    manage(:unlink, project_id: project.id)
    expect(history(channel).fetch("messages")).to be_empty
  end

  it "uses the account locale for the director without changing the session locale" do
    account.update!(locale: "it")
    original_locale = I18n.locale
    get path, headers: headers
    expect(data.fetch("rooms").sole.fetch("title")).to eq(I18n.t("member.coworker_chat.director", locale: :it))
    expect(I18n.locale).to eq(original_locale)
  end

  it "hides role history and its files after a project grant is withdrawn" do
    project = create(:project, organization:)
    manage(:link, project_id: project.id)
    role = manage(:add_role, project_ids: [ project.id ], name: "Reader", instructions: "Review")
    room = "puck-#{role.id}"
    send_message(room, history(room).fetch("token"), files: [ "Private" ])
    page = history(room)
    id = page.fetch("messages").sole.fetch("files").sole.fetch("id")
    manage(:revoke, project_id: project.id, puck_id: role.id)
    next_request
    get "#{path}/#{room}/files/#{id}", headers: headers
    expect(response).to have_http_status(:not_found)
    send_message(room, page.fetch("token"))
    expect(response).to have_http_status(:not_found)
    expect(history(channel).fetch("messages")).to be_empty
  end
end
