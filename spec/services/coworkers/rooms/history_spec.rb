# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local Coworkers chat" do
  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:other) { create(:membership, organization:).account }
  let(:project) { create(:project, organization:) }
  let(:team) { manage(:create, name: "LegalBloom") }
  let(:team_channel) { "team-#{team.id}" }
  let(:puck) { Coworkers::Puck.create!(organization:, account:, name: "Reader", instructions: "Review") }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def manage(action, **options)
    result = Coworkers::Teams::Manage.call(account:, organization:, action:, **options)
    raise result.error if result.err?

    result.value
  end

  def directory(person = account)
    Coworkers::Rooms::Directory.new(account: person, organization:)
  end

  def post(channel, body, person = account, token: history(channel, person).value&.token)
    Coworkers::Rooms::Post.call(account: person, organization:, channel:, body:, token:)
  end

  def history(channel, person = account)
    Coworkers::Rooms::History.call(account: person, organization:, channel:)
  end

  def previews(person = account)
    Coworkers::Rooms::History.call(account: person, organization:, channel: "director", previews: true).value.previews
  end

  def favorite(channel, selected = true, person = account, token: history(channel, person).value&.token)
    Coworkers::Rooms::Favorite.call(account: person, organization:, channel:, selected:, token:)
  end

  it "keeps the director first without creating a synthetic agent or writing on read" do
    expect { expect(directory.favorites.map(&:channel)).to eq([ "director" ]) }.not_to change(Coworkers::Puck, :count)
    expect(favorite("director", false)).to be_err
    expect { expect(history("director").value.messages).to be_empty }.not_to change(Chat::Conversation, :count)
    expect(directory.favorites.first).to be_director
  end

  it "removes a favorite once and ignores one that was never saved" do
    expect(favorite(team_channel, false)).to be_ok
    expect(favorite(team_channel)).to be_ok
    expect(directory.favorites.map(&:channel)).to eq([ "director", team_channel ])
    2.times { expect(favorite(team_channel, false)).to be_ok }
    expect(directory.favorites.map(&:channel)).to eq([ "director" ])
  end

  it "isolates private histories and team messages from general chat and notifications" do
    manage(:add_member, team_id: team.id, account_id: other.id)
    expect do
      expect(post("director", "Private")).to be_ok
      expect(post("puck-#{puck.id}", "Review")).to be_ok
      expect(post(team_channel, "Shared")).to be_ok
    end.not_to have_enqueued_job
    expect(history("director").value.messages.map(&:body)).to eq([ "Private" ])
    expect(history("director", other).value.messages).to be_empty
    expect(history("puck-#{puck.id}", other)).to be_err
    expect(history(team_channel, other).value.messages.map(&:body)).to eq([ "Shared" ])
    expect(Chat::Conversation.visible_to(account:, organization:)).to be_empty
    expect(Coworkers::Run.where(puck_id: puck.id)).to be_empty
  end

  it "does not restore prior messages or favorites after a new team membership" do
    manage(:add_member, team_id: team.id, account_id: other.id)
    expect(post(team_channel, "First")).to be_ok
    expect(favorite(team_channel, true, other)).to be_ok
    manage(:remove_member, team_id: team.id, account_id: other.id)
    expect(history(team_channel, other)).to be_err
    expect(post(team_channel, "Hidden", other)).to be_err
    manage(:add_member, team_id: team.id, account_id: other.id)
    expect(post(team_channel, "Next")).to be_ok
    expect(history(team_channel, other).value.messages.map(&:body)).to eq([ "Next" ])
    expect(directory(other).favorites.map(&:channel)).to eq([ "director" ])
  end

  it "rejects a stale roster, a changed identity and a receipt issued for another user" do
    token = history(team_channel).value.token
    manage(:add_member, team_id: team.id, account_id: other.id)
    expect(post(team_channel, "Sensitive", token:)).to be_err
    expect(favorite(team_channel, token:)).to be_err
    token = history(team_channel, other).value.token
    expect(post(team_channel, "Sensitive", token:)).to be_err
    expect(post("director", "Sensitive", other, token:)).to be_err
    manage(:remove_member, team_id: team.id, account_id: other.id)
    manage(:add_member, team_id: team.id, account_id: other.id)
    expect(post(team_channel, "Sensitive", other, token:)).to be_err
    expect(Chat::Message.where(organization:)).to be_empty
  end

  it "recognizes only an identical retry of the same signed submission" do
    token = history(team_channel).value.token
    expect(post(team_channel, "Same", token: nil)).to be_err
    expect(post(team_channel, "Same", token: token + "x")).to be_err
    original = post(team_channel, "Same ", token:).value
    expect(original).to be_persisted
    expect(post(team_channel, " Same", token:).value).to eq(original)
    expect(post(team_channel, "Other", token:)).to be_err
    expect(post(team_channel, "Same").value).not_to eq(original)
    expect(history(team_channel).value.messages.map(&:body)).to eq(%w[Same Same])
  end

  it "keeps previews, literals and cursors inside the authorized membership" do
    secret = post(team_channel, "Private 10%").value
    manage(:add_member, team_id: team.id, account_id: other.id)
    expect(previews(other)).to be_empty
    expect(post(team_channel, "First 100")).to be_ok
    expect(post(team_channel, "Second 10%")).to be_ok
    context = { account: other, organization:, channel: team_channel }
    expect(Coworkers::Rooms::History.call(**context, before: secret.id)).to be_err
    expect(Coworkers::Rooms::History.call(**context, query: "10%").value.messages.map(&:body)).to eq([ "Second 10%" ])
    expect(previews(other).values).to eq([ "Second 10%" ])
  end

  it "does not let a general chat participant send, read, subscribe to or receive a local post" do
    message = post(team_channel, "Private").value
    conversation = message.conversation
    Chat::Participant.ensure_for(conversation:, account: other)
    expect(conversation.accessible_by?(other)).to be(false)
    expect(Chat::Conversation.visible_to(organization:, account: other)).to be_empty
    expect(Chat::PostMessage.call(conversation:, author: other, params: { body: "Forbidden" })).to be_err
    edit = Chat::UpdateMessage.call(message:, author: account, body: "Edited", expected_updated_at: message.updated_at.iso8601(6))
    expect(edit).to be_err
    expect(Chat::DeleteMessage.call(message:)).to be_err
    expect(message.reload).to have_attributes(body: "Private", deleted_at: nil)
    expect(Chat::Notifications::Dispatch.call(message:).value).to eq(0)
    expect(Chat::Conversations::FindOrCreateChannel.call(organization:, contextable: conversation.contextable, actor: other)).to be_err
    expect { conversation.messages.create!(organization:, author: other, puck_author: puck, body: "Forged") }.to raise_error(ActiveRecord::RecordInvalid)
    expect(conversation.messages.reload).to eq([ message ])
  end

  it "separates two teams from the director and survives identical titles" do
    another = manage(:create, name: "CloseYourIt")
    shared = "team-#{another.id}"
    puck.update!(name: team.name)
    [ "director", team_channel, shared, "puck-#{puck.id}" ].each_with_index do |channel, index|
      expect(post(channel, "Text #{index}")).to be_ok
    end
    expect(history("director").value.messages.map(&:body)).to eq([ "Text 0" ])
    expect(history(team_channel).value.messages.map(&:body)).to eq([ "Text 1" ])
    expect(history(shared).value.messages.map(&:body)).to eq([ "Text 2" ])
    expect(history("puck-#{puck.id}").value.messages.map(&:body)).to eq([ "Text 3" ])
    expect(previews.values).to contain_exactly("Text 0", "Text 1", "Text 2", "Text 3")
  end

  it "uses a deterministic cursor when 31 posts share the same timestamp" do
    freeze_time do
      31.times { |index| expect(post("director", index.to_s)).to be_ok }
      first = history("director").value
      second = Coworkers::Rooms::History.call(account:, organization:, channel: "director", before: first.before).value
      expect(first.messages.size).to eq(30)
      expect(second.before).to be_nil
      expect((second.messages + first.messages).map(&:body)).to match_array((0..30).map(&:to_s))
    end
  end

  it "rejects expired receipts and other organizations without a shared tenant" do
    token = history("director").value.token
    travel 9.hours do
      expect(post("director", "Expired", token:)).to be_err
    end
    elsewhere = create(:organization)
    create(:membership, account:, organization: elsewhere, role: :owner)
    expect(Coworkers::Rooms::Post.call(account:, organization: elsewhere, channel: "director", body: "Wrong tenant", token:)).to be_err
    expect(Coworkers::Rooms::History.call(account:, organization: elsewhere, channel: team_channel)).to be_err
  end

  it "forgets old role conversations after a project is removed and restored" do
    manage(:link, team_id: team.id, project_id: project.id)
    role = manage(:add_role, team_id: team.id, name: "Reader", instructions: "Review", project_ids: [ project.id ])
    channel = "puck-#{role.id}"
    token = history(channel).value.token
    expect(post(channel, "First")).to be_ok
    manage(:unlink, team_id: team.id, project_id: project.id)
    expect(history(channel)).to be_err
    manage(:link, team_id: team.id, project_id: project.id)
    manage(:grant, team_id: team.id, project_id: project.id, puck_id: role.id)
    expect(post(channel, "Stale", token:)).to be_err
    expect(history(channel).value.messages).to be_empty
    expect(previews).to be_empty
  end

  it "validates the exact message length limit and rejects malformed text" do
    expect(post("director", "a" * 8000)).to be_ok
    expect(post("director", "a" * 8001)).to be_err
    expect(post("director", "Bad\u0000text")).to be_err
    expect(Coworkers::Rooms::History.call(account:, organization:, channel: "director", query: "Bad\u0000text")).to be_err
    expect(history("director").value.messages.size).to eq(1)
  end

  it "keeps Puck history and favorites private after ownership changes" do
    channel = "puck-#{puck.id}"
    expect(favorite(channel)).to be_ok
    expect(post(channel, "Private")).to be_ok
    puck.update!(account: other)
    expect(history(channel)).to be_err
    expect(history(channel, other).value.messages).to be_empty
    expect(directory.favorites.map(&:channel)).to eq([ "director" ])
    expect(previews).to be_empty
    expect(previews(other)).to be_empty
  end
end
