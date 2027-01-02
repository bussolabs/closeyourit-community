# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Team lead runs the tasks of a goal", type: :request do
  include_context "with a goal on a paired Mac"

  def waits_for(task) = Coworkers::TaskLink.where(task_id: task.id).pluck(:blocker_id)

  it "wakes the lead once when the goal is approved" do
    approve("Form", "Message")
    form, message = tasks
    taken = turn
    expect(taken).to include("role" => "lead", "goal" => { "title" => "Contacts", "outcome" => "People write to us" }, "message" => nil)
    expect(taken["tasks"]).to match([
      include("task" => code(form), "title" => "Form", "status" => "open", "role" => nil, "after" => []),
      include("task" => code(message), "after" => [ { "title" => "Form", "status" => "open" } ])
    ])
    receipt = answer(assign(form), assign(message, "Ada"), taken:)
    expect(receipt.pluck("status")).to eq(%w[applied applied])
    expect(answer(assign(form), assign(message, "Ada"), taken:)).to eq(receipt)
    expect(tasks.map(&:puck_id)).to eq([ teo.id, lead.id ])
    expect(turn(SecureRandom.uuid)).to be_nil
  end

  it "creates the missing role and gives it the task in the same answer" do
    approve("Form")
    role = { action: "add_role", name: "Eva", reason: "Nobody designs", instructions: "Design", projects: [ "CLUB" ] }
    expect(answer(role, assign(tasks.sole, "Eva")).pluck("status")).to eq(%w[applied applied])
    expect(Coworkers::Puck.find(tasks.sole.puck_id).name).to eq("Eva")
  end

  it "moves a task with its history and never while somebody is doing it" do
    approve("Form")
    task = tasks.sole
    answer(assign(task))
    shape = ->(role) { Coworkers::Goals::Shape.call(lead:, account:, command: assign(task, role).stringify_keys) }
    task.update!(status: "blocked")
    expect(shape.call("Ada")).to be_ok
    expect(task.reload).to have_attributes(status: "open", puck_id: lead.id)
    expect(task.events.pluck(:kind, :puck_id)).to eq([ [ "assigned", teo.id ], [ "assigned", lead.id ] ])
    task.update!(status: "working")
    expect(shape.call("Teo").error.message).to eq("task_in_progress")
  end

  it "divides a task inside its folder and keeps what it waited for" do
    approve("Form", "Message")
    form, message = tasks
    part = ->(title, after: [], folder: "app/contact/views") { { title:, outcome: "#{title} works", role: "Teo", folder:, after: } }
    divide = ->(*parts) { { action: "divide_task", task: code(message), reason: "Two skills", tasks: parts } }
    receipt = answer(divide.call(part.call("Text"), part.call("Color", folder: "config")), divide.call(part.call("Text"), part.call("Color", after: [ "Text" ])),
                     assign(message))
    expect(receipt.pluck("refusal")).to eq([ "outside_goal", nil, "invalid" ])
    text, color = tasks.last(2)
    expect([ text, color ].map(&:parent_id).uniq).to eq([ message.id ])
    expect(waits_for(text)).to eq([ form.id ])
    expect(waits_for(color)).to contain_exactly(form.id, text.id)
    expect([ text, color ].map(&:puck_id).uniq).to eq([ teo.id ])
    expect(Ticketing::Ticket.find(color.ticket_id).execution_destination).to eq("puckies")
  end

  it "cancels a task, closes its ticket and tells whoever waited for it" do
    approve("Form", "Message")
    form, message = tasks
    answer({ action: "cancel_task", task: code(form), reason: "No longer needed" }, assign(message))
    expect(form.reload.status).to eq("cancelled")
    expect(Ticketing::Ticket.find(form.ticket_id).status).to be_category_done
    Coworkers::Turn.open_work(Coworkers::Goal.sole, puck_id: lead.id)
    listed = turn(SecureRandom.uuid)["tasks"]
    expect(listed.sole).to include("title" => "Message", "after" => [ { "title" => "Form", "status" => "cancelled" } ])
  end

  it "refuses unknown tasks, roles and other teams' work" do
    approve("Form")
    task = tasks.sole
    other = manage(:create, name: "LegalBloom")
    stranger = manage(:add_role, team_id: other.id, name: "Eva", instructions: "Lead")
    refused = Coworkers::Goals::Shape.call(lead: stranger, account:, command: assign(task).stringify_keys)
    expect(refused.error.message).to eq("task_unavailable")
    expect(answer(assign(task, "Nobody"), { action: "assign_task", task: "CLUB-999", role: "Teo", reason: "x" }).pluck("refusal"))
      .to eq(%w[role_unavailable task_unavailable])
    expect(task.reload.puck_id).to be_nil
  end

  it "calls the lead again while a task has nobody" do
    approve("Form", "Message")
    form, = tasks
    answer(assign(form))
    again = turn
    expect(again["tasks"].pluck("role")).to eq([ "Teo", nil ])
    expect(Coworkers::Turn.waiting.count).to eq(1)
  end

  context "when another Mac takes the place of the first" do
    let(:new_secret) { SecureRandom.hex(32) }

    def replace_mac
      Coworkers::MacPairing.new(account:, organization:, token: new_secret).pair(confirmed: true, replace: true).value.device
    end

    def ask(mac, mac_secret, operation, values, status: :ok)
      allow_n_plus_one do
        post "/cli/v1/coworkers/macs/#{mac.id}/#{operation}", params: { device_token: mac_secret, **values }, headers:, as: :json
      end
      expect(response).to have_http_status(status)
      response.parsed_body["data"]
    end

    it "gives the waiting call of a goal to the new Mac" do
      approve("Form")
      waiting = Coworkers::Turn.waiting.sole
      mac = replace_mac
      attempt_id = SecureRandom.uuid
      expect(ask(mac, new_secret, :turn, { attempt_id: })["turn"]).to include("id" => waiting.id, "role" => "lead")
      ask(mac, new_secret, :answer, { turn_id: waiting.id, attempt_id:, reply: "Done.", commands: [ assign(tasks.sole) ] })
      expect(tasks.sole.puck_id).to eq(teo.id)
    end

    it "never takes an answer from both Macs" do
      approve("Form")
      taken = turn
      mac = replace_mac
      late = { turn_id: taken["id"], attempt_id: taken["attempt_id"], reply: "Late.", commands: [] }
      ask(device, secret, :answer, late, status: :not_found)
      travel(Coworkers::Turn::LEASE + 1.second) do
        attempt_id = SecureRandom.uuid
        expect(ask(mac, new_secret, :turn, { attempt_id: })["turn"]).to include("id" => taken["id"])
        ask(mac, new_secret, :answer, { turn_id: taken["id"], attempt_id:, reply: "New.", commands: [] })
        ask(device, secret, :answer, late, status: :not_found)
      end
      expect(Coworkers::Turn.find(taken["id"]).reply).to eq("New.")
    end
  end

  it "forgets the call when the goal is stopped" do
    approve("Form").update!(status: "stopped")
    expect(turn).to be_nil
  end

  it "refuses a division it cannot read and leaves the task whole" do
    approve("Form")
    form = tasks.sole
    part = ->(title, **fields) { { title:, outcome: "#{title} works", role: "Teo", folder: "app/contact", after: [] }.merge(fields) }
    shape = lambda do |*parts|
      command = { action: "divide_task", task: code(form), reason: "Two skills", tasks: parts }
      allow_n_plus_one { Coworkers::Goals::Shape.call(lead:, account:, command: JSON.parse(command.to_json)).error&.message }
    end
    expect(shape.call(part.call("Text"))).to eq("invalid")
    expect(shape.call(part.call("Text"), part.call("Color", extra: 1))).to eq("invalid")
    expect(shape.call(part.call("Text"), part.call("Color", outcome: 5))).to eq("invalid")
    expect(shape.call(part.call("Text"), part.call("Text"))).to eq("invalid")
    expect(shape.call(part.call("Text"), part.call("Color", after: [ "Nothing" ]))).to eq("invalid")
    expect(shape.call(part.call("Text"), part.call("Color", role: 7))).to eq("invalid")
    expect(tasks).to eq([ form ])
    expect(shape.call(part.call("Text"), part.call("Color"))).to be_nil
    expect(shape.call(part.call("Text"), part.call("Color"))).to eq("invalid")
    # A divided task closes with its parts, so nobody can take it whole.
    expect(Coworkers::Goals::Shape.call(lead:, account:, command: assign(form).stringify_keys).error.message).to eq("invalid")
    expect(tasks.size).to eq(3)
  end

  it "never gives a task to a role without the project, or resumes one nobody holds" do
    approve("Form")
    form = tasks.sole
    manage(:add_role, team_id: team.id, name: "Eva", instructions: "Design", project_ids: [])
    command = ->(fields) { Coworkers::Goals::Shape.call(lead:, account:, command: { "task" => code(form), "reason" => "Now" }.merge(fields)).error&.message }
    expect(command.call("action" => "assign_task", "role" => "Eva")).to eq("project_unavailable")
    expect(command.call("action" => "resume_task")).to eq("role_unavailable")
    expect(command.call("action" => "assign_task", "role" => "Teo")).to be_nil
    expect(command.call("action" => "resume_task")).to eq("invalid")
    form.reload.update!(status: "done")
    expect(command.call("action" => "cancel_task")).to eq("task_unavailable")
  end

  it "does not cancel a divided task while a part is being done" do
    approve("Form")
    form = tasks.sole
    part = ->(title) { { title:, outcome: "#{title} works", role: "Teo", folder: "app/contact", after: [] } }
    answer({ action: "divide_task", task: code(form), reason: "Two skills", tasks: [ part.call("Text"), part.call("Color") ] })
    tasks.last.update!(status: "working")
    cancel = { "action" => "cancel_task", "task" => code(form), "reason" => "No" }
    expect(Coworkers::Goals::Shape.call(lead:, account:, command: cancel).error.message).to eq("task_in_progress")
    expect(tasks.map(&:status)).to eq(%w[open open working])
  end
end
