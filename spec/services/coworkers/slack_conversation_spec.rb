require "rails_helper"

RSpec.describe Coworkers::SlackConversation do
  def message(index, user: "U1", **extra) = { "ts" => "1.#{index}", "user" => user, "text" => "Message #{index}" }.merge(extra.stringify_keys)

  def excerpt(messages, chosen: "1.1", public: true, **extra)
    described_class.excerpt(messages: messages, chosen_ts: chosen, user: "U1", public: public, **extra)
  end

  def note(result) = result.note(:en)

  it "copies everyone's messages from a public channel, and leaves the apps' out" do
    result = excerpt([ message(1), message(2, user: "U2"), message(3, bot_id: "B1"), message(4, subtype: "bot_message", user: nil),
                       message(5, subtype: "channel_join") ])
    expect(result.texts).to eq([ "Message 1", "Message 2" ])
    expect(note(result)).to be_nil
  end

  it "copies only the creator's messages from a conversation that is not public, and says how many are missing" do
    result = excerpt([ message(1, user: "U2"), message(2), message(3, user: "U2"), message(4) ], chosen: "1.3", public: false)
    expect(result.texts).to eq([ "Message 2", "Message 4" ])
    expect(result.texts.join).not_to include("Message 1", "Message 3")
    expect(note(result)).to eq("Messages not copied: 2 written by other people, because the conversation is not a public channel.")
  end

  it "says the strict rule applied because Slack did not say which conversation it is" do
    result = excerpt([ message(1, user: "U2"), message(2) ], chosen: "1.2", public: false, unverified: "missing_scope")
    expect(result.texts).to eq([ "Message 2" ])
    expect(result.unverified).to eq("missing_scope")
    expect(note(result)).to eq("Messages not copied: 1 written by other people, because Slack did not say whether the conversation is public.")
    expect(excerpt([ message(1) ], unverified: "missing_scope").unverified).to be_nil
  end

  it "keeps 20 of 30 messages: the first, the chosen one and the most recent" do
    result = excerpt((1..30).map { |index| message(index) }, chosen: "1.15")
    expect(result.texts).to eq([ 1, *12..30 ].map { |index| "Message #{index}" })
    expect(result.missing).to include("limit" => 10)
    expect(note(result)).to eq("Messages not copied: 10 beyond the limit of 20 messages.")
  end

  it "keeps the chosen message even when it is old" do
    result = excerpt((1..30).map { |index| message(index) }, chosen: "1.3")
    expect(result.texts).to eq([ 1, 3, *13..30 ].map { |index| "Message #{index}" })
  end

  it "drops the oldest replies first when the conversation is longer than a ticket" do
    long = "x" * 2000
    messages = [ message(1), message(2, text: long), message(3, text: long), message(4, text: long), message(5) ]
    result = excerpt(messages, chosen: "1.5")
    expect(result.texts).to eq([ "Message 1", long, "Message 5" ])
    expect(note(result)).to eq("Messages not copied: 2 older replies, to fit the length of a ticket.")
  end

  it "cuts a first message longer than a ticket instead of losing the chosen one, and says so" do
    first = "a" * 5000
    messages = [ message(1, text: first), message(2), message(3, text: "Chosen"), message(4) ]
    result = excerpt(messages, chosen: "1.3")
    expect(result.texts.drop(1)).to eq([ "Message 2", "Chosen", "Message 4" ])
    expect(result.texts.first).to start_with("aaa").and end_with("...")
    expect(result.texts.sum { |text| text.length + 2 }).to be <= described_class::BUDGET
    expect(result.missing).to include("length" => 0, "cut" => 1)
    expect(note(result)).to eq("Messages not copied: the end of 1 messages too long, to fit the length of a ticket.")
  end

  it "shares the room between a first and a chosen message both longer than a ticket" do
    messages = [ message(1, text: "a" * 5000), message(2, text: "b" * 3000), message(3, text: "c" * 5000) ]
    result = excerpt(messages, chosen: "1.3")
    expect(result.texts.map(&:first)).to eq(%w[a c])
    expect(result.texts.map(&:length)).to all(be > 1500)
    expect(result.texts.sum { |text| text.length + 2 }).to be <= described_class::BUDGET
    expect(result.missing).to include("length" => 1, "cut" => 2)
  end

  it "says when the thread was not read to its end" do
    expect(note(excerpt([ message(1) ], unread: true))).to eq("Messages not copied: the rest of the thread could not be read.")
  end

  it "plains Slack's mentions, links and escapes" do
    result = excerpt([ message(1, text: "<@U9> see <https://github.com/a/b|the repo> &amp; <https://x.test> &lt;ok&gt;") ])
    expect(result.texts).to eq([ "see the repo (https://github.com/a/b) & https://x.test <ok>" ])
  end

  describe ".read" do
    before { allow(Coworkers::Slack).to receive(:conversation).and_return("public" => true) }

    it "uses the chosen message alone when the app cannot read the thread, with the strict rule when Slack is silent" do
      allow(Coworkers::Slack).to receive_messages(conversation: { "public" => false, "error" => "missing_scope" },
                                                  thread_history: { "messages" => [], "complete" => false, "error" => "missing_scope" })
      own = described_class.read(channel: "C1", thread_ts: "1.1", message_ts: "1.2", user: "U1", fallback: message(2))
      expect(own.excerpt).to have_attributes(texts: [ "Message 2" ], error: "missing_scope")

      other = described_class.read(channel: "C1", thread_ts: "1.1", message_ts: "1.2", user: "U1", fallback: message(2, user: "U2"))
      expect(other.excerpt(solo: true)).to be_empty
    end

    it "reads Slack once, and lets the project widen the copy only in a private channel of the company" do
      messages = [ message(1, user: "U2"), message(2) ]
      allow(Coworkers::Slack).to receive(:thread_history).and_return("messages" => messages, "complete" => true, "error" => nil)
      read = -> { described_class.read(channel: "C1", thread_ts: "1.1", message_ts: "1.2", user: "U1") }

      allow(Coworkers::Slack).to receive(:conversation).and_return("public" => false, "private" => true)
      private_channel = read.call
      expect(private_channel.excerpt.texts).to eq([ "Message 2" ])
      expect(note(private_channel.excerpt)).to eq("Messages not copied: 1 written by other people, because the channel is private and other people read the project.")
      expect(private_channel.excerpt(solo: true).texts).to eq([ "Message 1", "Message 2" ])

      allow(Coworkers::Slack).to receive(:conversation).and_return("public" => false, "private" => false)
      expect(read.call.excerpt(solo: true).texts).to eq([ "Message 2" ])
      allow(Coworkers::Slack).to receive(:conversation).and_return("public" => false, "private" => false, "error" => "missing_scope")
      expect(read.call.excerpt(solo: true).texts).to eq([ "Message 2" ])
      expect(Coworkers::Slack).to have_received(:thread_history).exactly(3).times
    end

    it "lets the thread be read with the user token only where the app is a member" do
      allow(Coworkers::Slack).to receive(:thread_history).and_return("messages" => [], "complete" => true, "error" => nil)
      allow(Coworkers::Slack).to receive(:conversation).and_return("public" => true, "member" => true)
      described_class.read(channel: "C1", thread_ts: "1.1", message_ts: "1.2", user: "U1")
      expect(Coworkers::Slack).to have_received(:thread_history).with(channel: "C1", thread_ts: "1.1", member: true)

      allow(Coworkers::Slack).to receive(:conversation).and_return("public" => true)
      described_class.read(channel: "C1", thread_ts: "1.1", message_ts: "1.2", user: "U1")
      expect(Coworkers::Slack).to have_received(:thread_history).with(channel: "C1", thread_ts: "1.1", member: false)
    end

    it "gives as clues every message the rule allows, before the cut, and never another person's in the strict case" do
      messages = [ message(1, user: "U2", text: "CYRA link"), *(2..30).map { |index| message(index) } ]
      allow(Coworkers::Slack).to receive(:thread_history).and_return("messages" => messages, "complete" => true, "error" => nil)
      allow(Coworkers::Slack).to receive(:conversation).and_return("public" => false, "private" => true)
      thread = described_class.read(channel: "C1", thread_ts: "1.1", message_ts: "1.15", user: "U1")
      expect(thread.clues.size).to eq(29)
      expect(thread.clues).not_to include("CYRA link")
      expect(thread.clues(solo: true)).to include("CYRA link", "Message 3")
      expect(thread.excerpt.texts).not_to include("Message 3")
    end
  end
end
