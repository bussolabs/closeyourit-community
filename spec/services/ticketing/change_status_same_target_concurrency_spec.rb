# frozen_string_literal: true

require "rails_helper"
require "timeout"

RSpec.describe Ticketing::ChangeStatus, "concurrent requests for the same status" do
  self.use_transactional_tests = false

  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:open_status) { create(:ticket_status, organization:) }
  let(:in_progress) { create(:ticket_status, :in_progress, organization:) }
  let(:first_actor) do
    create(:account).tap { |account| create(:membership, account:, organization:) }
  end
  let(:second_actor) do
    create(:account).tap { |account| create(:membership, account:, organization:) }
  end
  let!(:ticket) do
    create(:ticket, organization:, project:, status: open_status, reporter: first_actor, reviewer: first_actor)
  end

  after do
    ticket.destroy! if ticket.persisted?
    organization.reload.destroy! if organization.persisted?
    first_actor.reload.destroy! if first_actor.persisted?
    second_actor.reload.destroy! if second_actor.persisted?
  end

  def wait_until_blocked(backend_pid, thread)
    Timeout.timeout(5) do
      loop do
        blockers = ActiveRecord::Base.connection.select_value(
          "SELECT cardinality(pg_blocking_pids(#{Integer(backend_pid)}))"
        )
        return if blockers.positive?

        raise "The second transition did not wait for the PostgreSQL lock" unless thread.alive?

        Thread.pass
      end
    end
  end

  def change_from_own_copy(actor, backend_pid: nil)
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      backend_pid&.push(connection.select_value("SELECT pg_backend_pid()"))
      own_copy = Ticketing::Ticket.find(ticket.id)
      Ticketing::ChangeStatus.call(channel: :web, organization:, ticket: own_copy,
                                   status_id: in_progress.id, actor:)
    end
  end

  it "records one event, notification and broadcast for two concurrent requests" do
    locked = Queue.new
    release = Queue.new
    notified = Queue.new
    broadcasts = Queue.new
    calls = Queue.new
    first = nil
    second = nil

    allow_any_instance_of(Ticketing::DependencyGuard).to receive(:lock_dependency_graph).and_wrap_original do |original|
      calls << true
      first_call = calls.size == 1
      original.call.tap do
        if first_call
          locked << true
          release.pop
        end
      end
    end
    allow(Ticketing::NotifyJob).to receive(:perform_later) { |**kwargs| notified << kwargs }
    allow_any_instance_of(described_class).to receive(:broadcast_status_change) { broadcasts << true }

    first = Thread.new { change_from_own_copy(first_actor) }
    Timeout.timeout(5) { locked.pop }
    second_pid = Queue.new
    second = Thread.new { change_from_own_copy(second_actor, backend_pid: second_pid) }
    wait_until_blocked(Timeout.timeout(5) { second_pid.pop }, second)
    release << true

    results = Timeout.timeout(10) { [ first.value, second.value ] }

    expect(results).to all(be_ok)
    expect(ticket.reload.status).to eq(in_progress)
    events = Ticketing::Event.where(ticket:, action: "status_changed")
    expect(events.count).to eq(1)
    expect(events.first.actor).to eq(first_actor)
    expect(events.first.data).to eq("status" => { "from" => open_status.label, "to" => in_progress.label })
    expect(notified.size).to eq(1)
    expect(notified.pop).to eq(event_id: events.first.id)
    expect(broadcasts.size).to eq(1)
  ensure
    release << true if release
    [ first, second ].compact.each do |thread|
      thread.kill if thread.alive?
      thread.join
    end
  end
end
