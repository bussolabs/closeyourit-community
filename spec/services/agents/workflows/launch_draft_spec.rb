# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe Agents::Workflows::LaunchDraft do
  self.use_transactional_tests = false

  let!(:organization) { create(:organization) }
  let!(:project) { create(:project, organization:) }
  let!(:repository) { create(:github_repository, project:) }
  let!(:actor) { create(:account) }
  let!(:membership) { create(:membership, organization:, account: actor, role: :owner) }
  let!(:ticket) { create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true, reporter: actor, reviewer: actor) }

  after do
    ticket.destroy! if ticket.persisted?
    organization.reload.destroy! if organization.persisted?
    actor.reload.destroy! if actor.persisted?
  end

  it "accepts just one concurrent confirmation and records the actor without storing text in history" do
    expect(described_class.call(ticket:, actor:, mode: "create")).to eq(:saved)
    revision = ticket.reload.agent_workflow.launch_draft.fetch("revision")
    ready = Queue.new
    gate = Queue.new
    workers = %w[first second].map do |prompt|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          record = Ticketing::Ticket.find(ticket.id)
          ready << true
          gate.pop
          described_class.call(ticket: record, actor:, mode: "confirm", revision:, prompt:)
        end
      end
    end
    results = Timeout.timeout(15) do
      2.times { ready.pop }
      2.times { gate << true }
      workers.map(&:value)
    end
    expect(results).to contain_exactly(:confirmed, :unavailable)
    audit = Ticketing::Event.where(ticket:, action: "agent_launch_confirmed").sole
    expect(audit.actor).to eq(actor)
    expect(audit.data).not_to have_key("text")
    expect(ticket.reload.agent_workflow.attempts).to be_empty
  ensure
    gate&.close
    workers&.each(&:join)
  end
end
