# frozen_string_literal: true

require "rails_helper"

RSpec.describe Coworkers::Conversation do
  let(:context) do
    { "identity" => { "name" => "Ada", "instructions" => "Be brief" }, "person" => { "name" => "Sam" },
      "approvedMemory" => "Likes tables", "learnedMemory" => [ "Works on Mondays" ], "mode" => "chat", "request" => "What is open?",
      "history" => [ { "kind" => "chat", "input" => "Hi", "output" => "Hello",
                       "actions" => [ { "kind" => "ticket", "subject" => "Fix login", "status" => "confirmed" } ],
                       "handoffs" => [ { "puck" => "Teo", "status" => "completed", "output" => "Done" } ] },
                     { "kind" => "chat", "input" => "Lost", "output" => "" } ] }
  end

  it "gives the model who it is, what it remembers and the request last" do
    messages = described_class.new(context).messages

    expect(messages.first[:role]).to eq("system")
    expect(messages.first[:content]).to include("Your name: Ada", "You are talking to: Sam", "Be brief", "Likes tables", "- Works on Mondays")
    expect(messages.last).to eq(role: "user", content: "What is open?")
  end

  it "keeps answered exchanges as real turns with the outcome of their actions" do
    turns = described_class.new(context).messages[1..-2]

    expect(turns.pluck(:role)).to eq(%w[user assistant])
    expect(turns.last[:content]).to include("Hello", '- ticket "Fix login": done', "- Teo (finished): Done")
  end

  it "puts the language rule after everything the person wrote" do
    expect(described_class.new(context).messages.first[:content]).to end_with(described_class::LANGUAGE_LAST)
  end

  it "marks an automatic check in its request" do
    expect(described_class.new(context.merge("mode" => "watch")).messages.last[:content]).to eq("[watch] What is open?")
  end

  it "knows whether the Puck has something to remember" do
    expect(described_class.new(context)).to be_remembers
    expect(described_class.new(context.except("approvedMemory", "learnedMemory"))).not_to be_remembers
  end
end
