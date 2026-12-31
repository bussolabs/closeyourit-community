# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe "Concurrent Coworkers chat submissions" do
  self.use_transactional_tests = false

  let!(:organization) { create(:organization) }
  let!(:account) { create(:membership, organization:, role: :owner).account }
  let!(:other) { create(:membership, organization:).account }
  let!(:team) { Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Team").value }
  let!(:channel) { "team-#{team.id}" }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  before { expect(change_member(:add_member)).to be_ok }

  after do
    Coworkers::Room.where(organization:).each(&:destroy!)
    team.reload.destroy!
    organization.reload.destroy!
    other.reload.destroy!
    account.reload.destroy!
  end

  def change_member(action)
    Coworkers::Teams::Manage.call(organization:, account:, team_id: team.id, action:, account_id: other.id)
  end

  def history(person)
    Coworkers::Rooms::History.call(organization:, account: person, channel:)
  end

  def submit(person, token)
    Coworkers::Rooms::Post.call(organization:, account: person, channel:, token:, body: "Same")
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

  it "creates a single room under concurrent first posts and distinguishes intentional repeats" do
    first = history(account).value.token
    second = history(other).value.token
    results = compete(-> { submit(account, first) }, -> { submit(other, second) }, -> { submit(account, first) })
    expect(results).to all(be_ok)
    expect(results.first.value).to eq(results.last.value)
    expect(Coworkers::Room.where(organization:).count).to eq(1)
    expect(Chat::Conversation.kind_coworker.where(organization:).count).to eq(1)
    expect(history(account).value.messages.map(&:author_id)).to contain_exactly(account.id, other.id)
    expect(history(other).value.messages.map(&:author_id)).to contain_exactly(account.id, other.id)
  end

  it "serializes membership removal against a post and never restores the old receipt" do
    token = history(other).value.token
    result, removal = compete(-> { submit(other, token) }, -> { change_member(:remove_member) })
    expect(removal).to be_ok
    expect(history(other)).to be_err
    expect(history(account).value.messages.size).to eq(result.ok? ? 1 : 0)
    expect(change_member(:add_member)).to be_ok
    expect(history(other).value.messages).to be_empty
    expect(submit(other, token)).to be_err
  end
end
