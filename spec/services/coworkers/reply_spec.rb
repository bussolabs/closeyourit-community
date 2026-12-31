# frozen_string_literal: true

require "rails_helper"

RSpec.describe Coworkers::Reply do
  let(:puck) { Coworkers::Puck.create!(account: create(:account), organization: create(:organization), name: "Ada", instructions: "Be brief") }
  let(:run) { puck.runs.create!(kind: "chat", input: "What is open?", status: "running", started_at: Time.current, tokens_reserved: 120_000) }
  let(:tools) { [ tool("list_projects"), tool("propose_ticket") ] }
  let(:context) { { "mode" => "chat", "request" => "What is open?", "railsTools" => tools, "limits" => { "deadlineSeconds" => 120, "tokenBudget" => 120_000 } } }
  let(:url) { "https://ai.example.test/v1/chat/completions" }
  let(:client) { Ai::Llm::Client.new(api_key: "k", base_url: "https://ai.example.test/v1", model: "m") }
  let(:sent) { [] }

  before { Current.organization = puck.organization }
  before { allow(Coworkers::Tools).to receive(:call).and_return({ projects: [ "Shop" ], total: 1 }) }

  def tool(name) = { "name" => name, "description" => name, "input_schema" => { "type" => "object", "properties" => {} } }
  def text(value, tokens: 10) = [ { choices: [ { delta: { content: value } } ] }, ending("stop", tokens) ]
  def ending(reason, tokens) = { choices: [ { delta: {}, finish_reason: reason } ], usage: { prompt_tokens: tokens, completion_tokens: 1 } }

  def uses(name, args = "{}", id: "call-#{SecureRandom.hex(3)}")
    head, tail = args[0, args.size / 2], args[(args.size / 2)..]
    [ { choices: [ { delta: { tool_calls: [ { index: 0, id: id, function: { name: name, arguments: head } } ] } } ] },
      { choices: [ { delta: { tool_calls: [ { index: 0, function: { arguments: tail } } ] } } ] }, ending("tool_calls", 10) ]
  end

  def answers(*turns)
    stub_request(:post, url).to_return do |request|
      sent << JSON.parse(request.body)
      { status: 200, body: turns.fetch(sent.size - 1).map { |event| "data: #{event.to_json}\n\n" }.join + "data: [DONE]\n\n" }
    end
  end

  def reply = described_class.new(run: run, context: context, client: client).call

  it "reads the data with a tool and answers with it" do
    answers(uses("list_projects", '{"page":1}'), text("One project: Shop."))

    expect(reply).to eq("One project: Shop.")
    expect(Coworkers::Tools).to have_received(:call).with(hash_including(run: run, name: "list_projects", args: { "page" => 1 }))
    expect(sent.last["messages"].last).to include("role" => "tool", "content" => { projects: [ "Shop" ], total: 1 }.to_json)
    expect(run.reload.tools.first).to include("name" => "mcp__coworkers__list_projects", "success" => true)
    expect(run.tokens_used).to eq(22)
  end

  it "sends an answer that read nothing back to read first, offering reads only" do
    answers(text("You have 12 projects."), uses("list_projects"), text("One project: Shop."))

    expect(reply).to eq("One project: Shop.")
    expect(sent[1]["tool_choice"]).to eq("required")
    expect(sent[1]["tools"].map { |entry| entry.dig("function", "name") }).to eq([ "list_projects" ])
    expect(sent[1]["messages"].to_s).not_to include("12 projects")
    expect(run.reload.output).not_to include("12 projects")
  end

  it "does not force a read on a Puck that may answer from memory" do
    context["approvedMemory"] = "Sam likes tea"
    answers(text("Sam likes tea."), text("Sam likes tea."))

    expect(reply).to eq("Sam likes tea.")
    expect(sent[1]).not_to have_key("tool_choice")
  end

  it "does not send back a reply when there is nothing to read" do
    context["railsTools"] = [ tool("propose_ticket") ]
    answers(text("Hello Sam, how can I help?"))

    expect(reply).to eq("Hello Sam, how can I help?")
  end

  it "does not run the same call twice and then answers without tools" do
    answers(uses("list_projects"), uses("list_projects"), text("One project: Shop."))

    expect(reply).to eq("One project: Shop.")
    expect(Coworkers::Tools).to have_received(:call).once
    expect(sent.last).not_to have_key("tools")
  end

  it "answers a made-up tool instead of failing" do
    answers(uses("list_projects"), uses("drop_database"), text("One project: Shop."))

    expect(reply).to eq("One project: Shop.")
    expect(Coworkers::Tools).to have_received(:call).once
  end

  it "samples a garbled call again and keeps it out of the conversation" do
    answers(uses("list_projects", '{"page":'), uses("list_projects"), text("One project: Shop."))

    expect(reply).to eq("One project: Shop.")
    expect(sent[1]["messages"].size).to eq(sent[0]["messages"].size)
  end

  it "asks once for the answer when the model only announces the next step" do
    answers(uses("list_projects"), text("Now I will check the projects"), text("One project: Shop."))

    expect(reply).to eq("One project: Shop.")
    expect(sent.last["messages"].last["content"]).to include("Reply now with what the tools returned")
  end

  it "tells the model a tool failed and marks it" do
    allow(Coworkers::Tools).to receive(:call).and_raise(Coworkers::Tools::UnknownCall)
    answers(uses("list_projects"), text("I could not read the projects, 1 error."))

    reply
    expect(sent.last["messages"].last["content"]).to eq("tool_unavailable_do_not_retry")
    expect(run.reload.tools.first["success"]).to be(false)
  end

  it "stops before spending more than the budget of the run" do
    context["limits"]["tokenBudget"] = 4000
    answers(uses("list_projects").tap { |events| events.last[:usage] = { prompt_tokens: 3000, completion_tokens: 10 } })

    expect { reply }.to raise_error(described_class::Failed, "token_budget_exceeded")
  end

  it "stops when the person asks for it" do
    answers(uses("list_projects"))
    allow(Coworkers::Tools).to receive(:call) { run.class.find(run.id).request_stop!; { total: 0 } }

    expect { reply }.to raise_error(described_class::Stopped)
    expect(sent.size).to eq(1)
  end

  it "stops reading as soon as the person may no longer use the Puck" do
    answers(uses("list_projects"))
    allow(Coworkers).to receive(:may_run?).and_return(true)
    allow(Coworkers::Tools).to receive(:call) { allow(Coworkers).to receive(:may_run?).and_return(false); { total: 0 } }

    expect { reply }.to raise_error(described_class::Stopped)
    expect(sent.size).to eq(1)
  end

  it "stops at the deadline of the run" do
    run.update!(started_at: 3.minutes.ago)

    expect { reply }.to raise_error(described_class::Failed, "deadline")
  end

  it "fails on an answer cut short by the provider" do
    answers([ { choices: [ { delta: { content: "Half an ans" }, finish_reason: "length" } ] } ])

    expect { reply }.to raise_error(described_class::Failed, "provider_response_incomplete")
  end
end
