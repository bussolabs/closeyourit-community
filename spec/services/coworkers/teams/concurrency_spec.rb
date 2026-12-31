# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe Coworkers::Teams::Manage, "concurrent team changes" do
  self.use_transactional_tests = false

  let!(:organization) { create(:organization) }
  let!(:account) { create(:membership, organization:, role: :owner).account }
  let!(:project) { create(:project, organization:) }

  def compete(action, **args)
    ready = Queue.new
    start = Queue.new
    workers = Array.new(2) do
      Thread.new do
        ApplicationRecord.connection_pool.with_connection do
          ready << true
          start.pop
          described_class.call(account:, organization:, action:, **args)
        end
      end
    end
    Timeout.timeout(20) do
      workers.size.times { ready.pop }
      workers.size.times { start << true }
      workers.map(&:value)
    end
  ensure
    workers.each do |worker|
      worker.kill if worker.alive?
      worker.join
    end
  end

  after do
    Coworkers::Team.where(organization:).destroy_all
    organization.reload.destroy!
    account.reload.destroy!
  end

  it "serializes duplicate creates, links and withdrawals without issuing a second identity" do
    results = compete(:create, name: "LegalBloom")
    expect(results).to all(be_ok)
    team = Coworkers::Team.where(organization:).sole
    expect(results.map { |result| result.value.id }.uniq).to eq([ team.id ])
    links = compete(:link, team_id: team.id, project_id: project.id)
    expect(links).to all(be_ok)
    link = team.links.sole
    expect(links.map { |result| result.value.id }.uniq).to eq([ link.id ])
    withdrawals = compete(:unlink, team_id: team.id, link_id: link.id)
    expect(withdrawals.count(&:ok?)).to eq(1)
    expect(withdrawals.find(&:err?).error.code).to eq("R404-COWORKERS-003")
    expect(team.links.reload).to be_empty
  end
end
