# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Personal action sources", type: :request do
  let(:org) { create(:organization) }
  let(:account) { create(:account) }
  let(:membership) { create(:membership, organization: org, account:) }
  let(:project) { create(:project, organization: org, name: "Visible project") }
  let(:source) { PersonalActionSource.create!(membership:, provider: "gmail") }

  before do
    membership
    create(:project_membership, project:, account:)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  it "discards late sync results after a reconnect" do
    other = PersonalActionSource.find(source.id)
    other.update!(authorization: {}.to_json)
    source.record("item" => "Stale action")
    expect(source.reload.items).to be_empty
  end

  it "queues a check for each connected source and handles an incomplete authorization privately" do
    source.update!(authorization: {}.to_json)
    expect { Intake::RefreshJob.perform_now }.to have_enqueued_job(Intake::SyncJob).with(source.id)
    Intake::SyncJob.perform_now(source.id)
    expect(source.reload).to be_failed
    expect(source.items).to be_empty
  end

  it "offers native providers and rejects callbacks without a matching flow" do
    get member_action_sources_path
    expect(response.body).to include("Google Calendar", "Gmail", "Plaud")
    post member_action_sources_path, params: { provider: "external" }
    expect(response.status).to eq(400)
    get callback_member_action_sources_path
    expect(response.status).to eq(403)
  end

  it "keeps previews private until shared once and remembers decisions across refreshes" do
    item = Digest::SHA256.hexdigest("review")
    source.record(item => "Review changes")
    hidden = create(:project, organization: org, name: "Hidden project")
    get member_action_sources_path
    expect(response.body).to include("Review changes", "Visible project")
    expect(response.body).not_to include("Hidden project")
    patch member_action_source_path(source), params: { item:, project_id: hidden.id }
    expect(response.status).to eq(404)
    expect { patch member_action_source_path(source), params: { item:, project_id: project.id } }
      .to change(project.ideas, :count).by(1)
    source.reload.record(item => "Review changes")
    expect(source.items.compact).to be_empty
    patch member_action_source_path(source), params: { item:, project_id: project.id }
    expect(response.status).to eq(404)
  end

  it "isolates other memberships and supports dismissal and disconnect" do
    other = PersonalActionSource.create!(membership: create(:membership, organization: org), provider: "calendar")
    other.record("entry" => "Private meeting")
    source.record("item" => "Review changes")
    get member_action_sources_path
    expect(response.body).not_to include("Private meeting")
    delete member_action_source_path(other)
    expect(response.status).to eq(404)
    patch member_action_source_path(source), params: { item: "item", dismiss: "1" }
    expect(source.reload.items.compact).to be_empty
    delete member_action_source_path(source)
    expect(PersonalActionSource.exists?(source.id)).to be(false)
  end

  it "extracts explicit actions from inline text and skips completed, quoted and sensitive lines" do
    text = "TODO: Review changes\n- [ ] Publish results\n- [x] Done\n> TODO: Old\nTODO: https://example.org"
    plain = Intake::Reader.plain("parts" => [
      { "mimeType" => "text/plain", "body" => { "data" => Base64.urlsafe_encode64(text) } },
      { "filename" => "private", "mimeType" => "text/plain" }
    ])
    expect(Intake::Reader.titles(plain)).to eq([ "Review changes", "Publish results" ])
    expect(Intake::Reader.titles("Meeting")).to be_empty
  end
end
