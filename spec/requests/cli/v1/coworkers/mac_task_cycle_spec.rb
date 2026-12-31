# frozen_string_literal: true

require "rails_helper"

RSpec.describe "A Puck takes, does and delivers the tasks of a goal", type: :request do
  include_context "with a goal on a paired Mac"

  let(:proof) do
    { base: "a" * 64, test: "b" * 64, examples: 3, failures: 0,
      files: [ { path: "app/contact/form.rb", digest: "c" * 64, lines: 10 }, { path: "test/form_test.rb", digest: "d" * 64, lines: 5 } ] }
  end

  def take(id = SecureRandom.uuid) = request_mac(:take, { attempt_id: id }).fetch("task")

  def report(taken, outcome, note: "Here is why", evidence: (proof if outcome == "delivered"), status: :ok)
    request_mac(:report, { attempt_id: taken.fetch("attempt_id"), outcome:, note:, evidence:, learned: nil }, status:)
  end

  def start(*titles, chain: true, role: "Teo")
    approve(*titles, chain:)
    answer(*tasks.map { |task| assign(task, role) })
  end

  def command(action, task, reason: "Because") = { action:, task: code(task), reason: }

  # The Mac repeats the tests on the last delivery and adds the result by itself.
  def accept(task, **check)
    last = allow_n_plus_one { Coworkers::TaskAttempt.where(task_id: task.id).order(:created_at).last }
    command("accept_task", task).merge(check: { attempt_id: last.id, examples: 3, failures: 0, **check })
  end
  def states = tasks.map(&:status)
  def waiting_for = tasks.map(&:waits_for)

  it "starts without a message, delivers, and the next task begins after the lead accepts" do
    start("Form", "Guide")
    id = SecureRandom.uuid
    taken = take(id)
    expect(taken).to include("task" => code(tasks.first), "folder" => "app/contact", "name" => "Teo", "instructions" => "Write code",
                             "project_id" => project.id, "goal" => { "title" => "Contacts", "outcome" => "People write to us", "other_tasks" => [ "Guide" ] })
    expect(take(id)).to eq(taken)
    expect(take).to be_nil
    request_mac(:keep, { attempt_id: id })
    expect(report(taken, "delivered")).to include("outcome" => "delivered", "status" => "delivered")
    expect(report(taken, "delivered")).to include("status" => "delivered")
    # The guide waits for a finished form, not for a delivered one.
    expect(take).to be_nil

    review = turn
    expect(review["tasks"].first).to include("status" => "delivered", "waits_for" => "lead")
    expect(review["tasks"].first["history"].last).to include("kind" => "delivered", "note" => "Here is why")
    expect(review["tasks"].first["delivery"]).to eq("attempt_id" => id, "project_id" => project.id, "files" => proof[:files].map { |file| file.slice(:path, :digest).stringify_keys })
    expect(answer(accept(tasks.first), taken: review).pluck("status")).to eq([ "applied" ])
    expect(Ticketing::Ticket.find(tasks.first.ticket_id).status).to be_category_done
    guide = take
    expect(guide).to include("title" => "Guide", "after" => [ { "title" => "Form", "status" => "done" } ])
    report(guide, "delivered")
    answer(accept(tasks.last))
    expect(Coworkers::Goal.sole.status).to eq("completed")
    expect(turn).to be_nil
  end

  it "calls the lead once, with every result of the round" do
    start("Form", "Guide", "Page", chain: false)
    2.times { report(take, "delivered") }
    expect(turn).to be_nil
    report(take, "blocked", note: "Which colour?")
    expect(Coworkers::Turn.waiting.count).to eq(1)
    expect(turn["tasks"].pluck("status")).to eq(%w[delivered delivered blocked])
  end

  it "calls back who failed once, then the lead decides" do
    start("Form")
    report(take, "failed", note: "The test stays red")
    expect(states).to eq([ "open" ])
    again = take
    expect(again["history"].last).to include("kind" => "failed", "note" => "The test stays red")
    report(again, "failed")
    expect([ states, waiting_for ]).to eq([ [ "blocked" ], [ "lead" ] ])
    expect(answer(accept(tasks.first), command("resume_task", tasks.first, reason: "Start from the label")).pluck("refusal"))
      .to eq([ "nothing_delivered", nil ])
    expect(take["history"].last).to include("kind" => "resumed", "note" => "Start from the label")
  end

  it "takes back the task of a Mac that disappeared, and still accepts a late delivery" do
    start("Form")
    taken = take
    travel 1.minute do
      request_mac(:keep, { attempt_id: taken["attempt_id"] }, status: :conflict)
      expect(turn).to be_nil
      expect(states).to eq([ "open" ])
      expect(report(taken, "delivered")).to include("status" => "delivered")
    end
  end

  it "refuses a late delivery when somebody else has the task" do
    start("Form")
    taken = take
    travel 1.minute do
      expect(take["attempt_id"]).not_to eq(taken["attempt_id"])
      report(taken, "delivered", status: :conflict)
    end
  end

  it "climbs from the lead to the director and only then to the person" do
    start("Form")
    report(take, "blocked", note: "Which colour?")
    2.times { answer }
    expect(waiting_for).to eq([ "director" ])
    asked = turn
    expect(asked).to include("role" => "director", "goal" => include("title" => "Contacts"))
    expect(asked["tasks"].sole).to include("status" => "blocked", "waits_for" => "director")
    expect(answer(accept(tasks.first), taken: asked).pluck("refusal")).to eq([ "nothing_delivered" ])
    expect([ waiting_for, turn ]).to eq([ [ "owner" ], nil ])

    answers = Coworkers::Goals::Answer
    expect(answers.call(account:, organization:, task_id: tasks.first.id, decision: "resume", note: " ")).to be_err
    expect(answers.call(account: create(:account), organization:, task_id: tasks.first.id, decision: "drop").error.status).to eq(:not_found)
    expect(answers.call(account:, organization:, task_id: tasks.first.id, decision: "resume", note: "Blue")).to be_ok
    expect(take["history"].last).to include("kind" => "reopened", "note" => "Blue")
  end

  it "lets the director move a stuck task and the person drop it" do
    start("Form")
    report(take, "blocked")
    2.times { answer }
    expect(answer(command("resume_task", tasks.first, reason: "Use the label")).pluck("status")).to eq([ "applied" ])
    report(take, "blocked")
    tasks.first.update!(waits_for: "owner")
    dropped = allow_n_plus_one { Coworkers::Goals::Answer.call(account:, organization:, task_id: tasks.first.id, decision: "drop") }
    expect(dropped).to be_ok
    expect(Coworkers::Goal.sole.status).to eq("stopped")
  end

  it "never bounces forever between the lead and a Puck" do
    start("Form")
    5.times do
      report(take, "blocked")
      answer(command("resume_task", tasks.first))
    end
    report(take, "blocked")
    expect([ waiting_for, turn ]).to eq([ [ "owner" ], nil ])
  end

  it "accepts only the last delivery, after its tests passed again" do
    start("Form")
    first = take
    report(first, "delivered")
    refused = [ command("accept_task", tasks.first), accept(tasks.first, failures: 1), accept(tasks.first, examples: 0) ]
    expect(answer(*refused, command("resume_task", tasks.first)).pluck("refusal")).to eq([ "invalid", "not_checked", "not_checked", nil ])
    report(take, "delivered")
    expect(answer(accept(tasks.first, attempt_id: first["attempt_id"]), accept(tasks.first)).pluck("refusal")).to eq([ "not_checked", nil ])
    expect(states).to eq([ "done" ])
  end

  it "asks the person after two corrections that did not settle it, and takes a yes" do
    start("Form")
    3.times do
      expect(waiting_for).to eq([ nil ])
      report(take, "delivered")
      answer(command("resume_task", tasks.first, reason: "The label is still wrong"))
    end
    expect([ states, waiting_for, turn, take ]).to eq([ [ "blocked" ], [ "owner" ], nil, nil ])

    answers = Coworkers::Goals::Answer
    ask = ->(decision, **note) { allow_n_plus_one { answers.call(account:, organization:, task_id: tasks.first.id, decision:, **note) } }
    expect(ask.call("accept")).to be_err
    expect(ask.call("resume", note: "Use the short label")).to be_ok
    report(take, "delivered")
    3.times { answer }
    expect([ states, waiting_for ]).to eq([ [ "delivered" ], [ "owner" ] ])
    expect(ask.call("accept")).to be_ok
    expect([ states, Coworkers::Goal.sole.status ]).to eq([ [ "done" ], "completed" ])
  end

  it "lets the director judge the lead's own work and refuses work without proof" do
    start("Form", role: "Ada")
    taken = take
    outside = proof.merge(files: [ { path: "config/secrets.rb", digest: "c" * 64, lines: 1 } ])
    [ nil, proof.merge(failures: 1), proof.merge(files: []), outside ].each { |evidence| report(taken, "delivered", evidence:, status: :unprocessable_content) }
    report(taken, "blocked", evidence: proof, status: :unprocessable_content)
    report(taken, "delivered")
    asked = turn
    expect([ states, waiting_for, asked["role"] ]).to eq([ [ "delivered" ], [ "director" ], "director" ])
    expect(Coworkers::Goals::Shape.call(lead:, account:, command: accept(tasks.first).deep_stringify_keys).error.message).to eq("own_work")
    expect(answer(accept(tasks.first), taken: asked).pluck("status")).to eq([ "applied" ])
    expect(states).to eq([ "done" ])
  end

  it "gives the tasks of a suspended role back to the lead and waits for a project taken away" do
    start("Form", "Guide", chain: false)
    manage(:disable, team_id: team.id, puck_id: teo.id)
    expect(turn["tasks"].pluck("role")).to eq([ nil, nil ])
    team.links.destroy_all
    expect(take).to be_nil
    expect(waiting_for).to eq(%w[owner owner])
  end

  it "asks the person about a task nobody gave to anybody, and calls the lead again after the answer" do
    approve("Form")
    3.times { answer }
    expect([ states, waiting_for ]).to eq([ [ "blocked" ], [ "owner" ] ])
    result = allow_n_plus_one do
      Coworkers::Goals::Answer.call(account:, organization:, task_id: tasks.first.id, decision: "resume", note: "Give it to Teo")
    end
    expect(result).to be_ok
    expect(turn["tasks"].sole).to include("status" => "open", "role" => nil)
  end

  it "stops the Mac when the goal is stopped" do
    start("Form")
    taken = take
    Coworkers::Goal.sole.update!(status: "stopped")
    request_mac(:keep, { attempt_id: taken["attempt_id"] }, status: :conflict)
    expect(take).to be_nil
  end

  it "refuses a reservation that is malformed, unknown or already over" do
    approve("Form")
    answer(assign(tasks.sole))
    request_mac(:take, { attempt_id: "not-a-uuid" }, status: :conflict)
    request_mac(:keep, { attempt_id: SecureRandom.uuid }, status: :conflict)
    id = SecureRandom.uuid
    first = request_mac(:take, { attempt_id: id })
    expect(request_mac(:take, { attempt_id: id })).to eq(first)
    allow_n_plus_one { Coworkers::TaskAttempt.find(id).update!(expires_at: 1.minute.ago) }
    request_mac(:take, { attempt_id: id }, status: :conflict)
    request_mac(:keep, { attempt_id: id }, status: :conflict)
  end
end
