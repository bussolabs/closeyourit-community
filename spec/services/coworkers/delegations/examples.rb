# frozen_string_literal: true

require_relative "../plans/examples"

RSpec.shared_context "approved team handoff" do
  include_context "local plan operator"

  let(:team) { Coworkers::Teams::Manage.call(account:, organization:, action: :create, name: "Guide").value }
  let(:channel) { "team-#{team.id}" }
  let(:room_context) { { account:, organization:, channel: } }
  let(:leader) do
    command(:link, project_id: project.id)
    command(:add_role, project_ids: [ project.id ], name: "Responsabile", instructions: "Review")
  end
  let(:specialist) { report_to(leader, "Specialista") }
  let(:handoff_event) { create_request }
  let(:handoff_plan) { prepare(**handoff_options).value }

  def command(action, **options)
    result = Coworkers::Teams::Manage.call(account:, organization:, team_id: team.id, action:, **options)
    raise result.error if result.err?

    result.value
  end

  def report_to(parent, name)
    role = command(:add_role, project_ids: [ project.id ], name:, instructions: "Check")
    command(:report_to, puck_id: role.id, supervisor_id: parent.id, expected_version: team.reload.hierarchy_version)
    role
  end

  def create_request(item = ticket)
    specialist
    boundary
    token = Coworkers::Rooms::History.call(**room_context).value.token
    boundary
    selected = Coworkers::Rooms::Tickets.call(**room_context, token:, query: item.code).value.sole
    boundary
    request = Coworkers::Rooms::Post.call(**room_context, token:, body: "Check the manifest", ticket_token: selected[:token], mention: "lead")
    expect(request).to be_ok
    event = Coworkers::RoomEvent.find_by!(message_id: request.value.id)
    %i[arrive accept].each do |operation|
      boundary
      device.with_lock do
        expect(Coworkers::Rooms::Inbox.call(device:, operation:, input: event.envelope.stringify_keys)).to be_ok
      end
    end
    boundary
    event.reload
  end

  # In HTTP tests each fixture operation above represents an independent request.
  def boundary
    return unless RSpec.current_example.metadata[:type] == :request

    Prosopite.finish
    Prosopite.scan
  end

  def handoff_options = { event_id: handoff_event.id, specialist_id: specialist.id }

  def approve_handoff
    expect(handoff_plan).to include("delegation" => [ team, leader, specialist ].map { |role| "#{role.name} · #{role.id.first(8)}" })
    expect(decide(handoff_plan)).to be_ok
    assignment
  end

  def delegation = Coworkers::Delegation.find_by!(assignment_id: assignment.id)

  def offers
    device.with_lock do
      Coworkers::Assignments::Dispatch.call(device:, operation: :events, input: {}).value.fetch(:events)
    end
  end
end
