# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe Coworkers::MacPairing do
  self.use_transactional_tests = false

  let!(:organization) { create(:organization) }
  let!(:account) { create(:account) }
  let(:token) { SecureRandom.hex(32) }

  before { create(:membership, account:, organization:, role: :owner) }

  after do
    organization.reload.destroy!
    account.reload.destroy!
  end

  def client(secret = token)
    described_class.new(account: Accounts::Account.find(account.id),
                        organization: Organizations::Organization.find(organization.id), token: secret)
  end

  def concurrent(*requests)
    ready = Queue.new
    start = Queue.new
    workers = requests.map do |request|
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
      workers.map(&:value)
    end
  ensure
    workers.each do |worker|
      worker.kill if worker.alive?
      worker.join
    end
  end

  it "serializes competing installations and their retries on a single organization" do
    first = token
    second = SecureRandom.hex(32)
    requests = [ first, second, first, second ].map { |secret| -> { client(secret).pair(confirmed: true) } }
    results = concurrent(*requests)
    successes = results.select(&:ok?).map(&:value)
    expect(successes.map(&:created)).to contain_exactly(true, false)
    expect(results.select(&:err?).map { |result| result.error.code }).to eq(%w[R409-COWORKERS-010 R409-COWORKERS-010])
    expect(successes.map { |receipt| receipt.device.id }.uniq.sole).to eq(Coworkers::Device.macs.where(organization:).sole.id)
  end

  it "never resurrects a pairing when disconnect, retry and heartbeat race" do
    id = client.pair(confirmed: true).value.device.id
    results = concurrent(-> { client.disconnect(id) }, -> { client.heartbeat(id) }, -> { client.pair(confirmed: true) })
    expect(results.first).to be_ok
    expect(Coworkers::Device.macs.where(organization:).sole.revoked_at).to be_present
    expect(client.heartbeat(id)).to be_err
    expect(client.pair(confirmed: true)).to be_err
  end
end
