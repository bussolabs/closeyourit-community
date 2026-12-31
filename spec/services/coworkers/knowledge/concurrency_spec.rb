# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe "Concurrent team knowledge revisions" do
  self.use_transactional_tests = false

  let(:organization) { create(:organization) }
  let(:account) { create(:membership, organization:, role: :owner).account }
  let(:team) { Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Team").value }
  let(:context) { { account:, organization:, team_id: team.id } }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  before { context }

  after do
    Coworkers::KnowledgeEntry.where(organization_id: organization.id).delete_all
    team.reload.destroy!
    organization.reload.destroy!
    account.reload.destroy!
  end

  def suggest(**options)
    Coworkers::Knowledge::Suggest.call(**context, title: "Rule", source: "Review", body: "Text", **options)
  end

  def approve(row)
    Coworkers::Knowledge::Decide.call(**context, id: row.id, version: row.version, command: "approve", confirmed: true)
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

  it "keeps one pending version and makes one review effective on simultaneous submissions" do
    first = suggest.value
    expect(approve(first)).to be_ok
    args = { previous_id: first.id, expected_version: first.version }
    replies = compete(-> { suggest(**args, body: "Option A") }, -> { suggest(**args, body: "Option B") })
    expect(replies.count(&:ok?)).to eq(1)
    replacement = replies.find(&:ok?).value
    expect(replacement.version).to eq(2)
    decisions = compete(-> { approve(replacement) }, -> { approve(replacement) })
    expect(decisions.count(&:ok?)).to eq(1)
    expect(Coworkers::Knowledge::Browse.call(**context).value.entries.sole.id).to eq(replacement.id)
    expect(Coworkers::Knowledge::Browse.call(**context, view: "history").value.entries.sole.id).to eq(first.id)
  end

  it "makes identical retries safe but refuses a changed draft with the same receipt" do
    token = Coworkers::Knowledge::Browse.call(**context).value.token
    replies = compete(-> { suggest(token:) }, -> { suggest(token:) })
    expect(replies).to all(be_ok)
    expect(replies.map { |result| result.value.id }.uniq.length).to eq(1)
    expect(suggest(token:, body: "Changed")).to be_err
  end
end
