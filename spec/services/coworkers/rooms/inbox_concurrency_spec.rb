# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe "Concurrent room event receipts" do
  self.use_transactional_tests = false

  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:project) { create(:project, organization:) }
  let(:team) { Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Team").value }
  let(:channel) { "team-#{team.id}" }
  let(:context) { { account:, organization:, channel: } }
  let(:secret) { SecureRandom.hex(32) }
  let(:pairing) { Coworkers::MacPairing.new(account:, organization:, token: secret) }
  let!(:device) { pairing.pair(confirmed: true).value.device }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  before do
    Coworkers::Teams::Manage.call(account:, organization:, team_id: team.id, action: :link, project_id: project.id)
    @lead = Coworkers::Teams::Manage.call(account:, organization:, team_id: team.id, action: :add_role,
      project_ids: [ project.id ], name: "Leader", instructions: "Review").value
    @page = Coworkers::Rooms::History.call(**context).value
  end

  after do
    Coworkers::Room.where(organization:).each(&:destroy!)
    device.reload.destroy!
    team.roles.reload.destroy_all
    team.reload.destroy!
    organization.reload.destroy!
    account.reload.destroy!
  end

  def post_event(token: @page.token, mention: nil)
    Coworkers::Rooms::Post.call(**context, body: "Same text", token:, mention:)
  end

  def dispatch(operation, input = {})
    ApplicationRecord.transaction do
      contact = pairing.heartbeat(device.id)
      next contact if contact.err?

      Coworkers::Rooms::Inbox.call(device: contact.value.device, operation:, input: input.stringify_keys)
    end
  end

  def compete(*requests)
    ready = Queue.new
    start = Queue.new
    threads = requests.map do |request|
      Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          ready << true
          start.pop
          request.call
        end
      end
    end
    Timeout.timeout(20) do
      requests.size.times { ready.pop }
      requests.size.times { start << true }
      threads.map(&:value)
    end
  ensure
    threads.each do |thread|
      thread.kill if thread.alive?
      thread.join
    end
  end

  it "deduplicates competing submissions, arrivals and accepts while preserving the original timestamp" do
    replies = compete(-> { post_event }, -> { post_event })
    expect(replies).to all(be_ok)
    expect(replies.map { |item| item.value.id }.uniq.length).to eq(1)
    event = Coworkers::RoomEvent.where(organization_id: organization.id).sole
    %i[arrive accept].each do |operation|
      results = compete(-> { dispatch(operation, event.envelope) }, -> { dispatch(operation, event.envelope) })
      expect(results).to all(be_ok)
      expect(results.first.value).to eq(results.last.value)
    end
    accepted = event.reload.accepted_at
    expect(accepted).to be_present
    expect(dispatch(:accept, event.envelope)).to be_ok
    expect(event.reload.accepted_at).to eq(accepted)
    expect(dispatch(:inbox).value[:events]).to be_empty
  end

  it "never leaves pending work behind a concurrent device revocation" do
    sent, disconnected = compete(-> { post_event }, -> { pairing.disconnect(device.id) })
    expect(disconnected).to be_ok
    expect(Coworkers::RoomEvent.pending.where(device_id: device.id)).to be_empty
    expect(dispatch(:inbox)).to be_err
    expect(sent.ok? ? Coworkers::RoomEvent.find_by!(device_id: device.id).withdrawn_at : device.reload.revoked_at).to be_present
  end

  it "does not skip a lower UUID committed after the cursor was saved" do
    saved = post_event(mention: "inform").value
    written = Queue.new
    release = Queue.new
    slow = Thread.new do
      ApplicationRecord.connection_pool.with_connection do
        Coworkers::RoomEvent.transaction do
          # Delay publication alone so the two transactions can commit in reverse order.
          event = Coworkers::RoomEvent.create!(id: "00000000-0000-4000-8000-000000000001", message: saved,
            organization_id: organization.id, account_id: account.id, team_id: team.id, recipient_id: @lead.id,
            recipient_identity: @page.routing.lead.identity, device_id: device.id, routing: "lead")
          written << event.id
          release.pop
        end
      end
    end
    Timeout.timeout(20) do
      late_id = written.pop
      token = Coworkers::Rooms::History.call(**context).value.token
      fast = post_event(token:).value
      first = dispatch(:inbox).value
      envelope = first[:events].sole.except(:team_id)
      expect(envelope[:message_id]).to eq(fast.id)
      expect(dispatch(:arrive, envelope)).to be_ok
      expect(dispatch(:accept, envelope)).to be_ok
      release << true
      slow.value
      expect(dispatch(:inbox, cursor: first[:cursor]).value[:events].sole[:event_id]).to eq(late_id)
    end
  ensure
    release << true
    slow&.join
  end
end
