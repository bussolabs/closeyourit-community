require "rails_helper"

RSpec.describe Coworkers::Slack do
  before { allow(ENV).to receive(:[]).and_call_original }

  def configure(secret: "slack-test-secret", token: "xoxb-test")
    allow(ENV).to receive(:[]).with("SLACK_SIGNING_SECRET").and_return(secret)
    allow(ENV).to receive(:[]).with("SLACK_BOT_TOKEN").and_return(token)
  end

  describe ".verified?" do
    it "refuses every request when no signing secret is set" do
      configure(secret: nil)
      expect(described_class.verified?(timestamp: Time.current.to_i.to_s, signature: "v0=x", body: "{}")).to be(false)
    end

    it "refuses a timestamp that is not a number" do
      configure
      expect(described_class.verified?(timestamp: "soon", signature: "v0=x", body: "{}")).to be(false)
    end
  end

  describe "queue expiry replies" do
    %i[reaper admission].each do |path|
      %i[it en].each do |locale|
        it "sends one #{locale} queue-full explanation via #{path}, including an unavailable engine" do
          configure
          allow(Coworkers).to receive(:enabled?).and_return(true)
          allow(Coworkers).to receive(:remote?).and_return(true)
          account = create(:account, locale: locale.to_s)
          organization = create(:organization)
          create(:membership, account: account, organization: organization, role: :owner)
          puck = Coworkers::Puck.create!(account: account, organization: organization, name: "Help", instructions: "x")
          run = puck.runs.create!(kind: "chat", input: "Hello", channel: "slack",
            channel_ref: { "channel" => "C1", "thread_ts" => "1.1" }, created_at: 11.minutes.ago)
          reply = stub_request(:post, "https://slack.com/api/chat.postMessage")
            .with(body: { channel: "C1", thread_ts: "1.1", text: "Help: #{I18n.t('member.coworkers.queue_expired', locale: locale)}" }.to_json)
            .to_return(body: { ok: true }.to_json)
          if path == :reaper
            Coworkers::ReapJob.perform_now
          else
            Coworkers::Start.call(puck: puck, kind: "chat", input: "Try again")
          end
          Coworkers::ReapJob.perform_now
          expect(run.reload.error_code).to eq(Coworkers::Limits::QUEUE_EXPIRED)
          expect(reply).to have_been_requested.once
          expect(I18n.t("member.coworkers.queue_expired", locale: locale)).to include(locale == :it ? "motore non era disponibile" : "engine was unavailable")
        end
      end
    end
  end

  # CYRA-1204 — the thread is context: other people's messages, or a thread Slack did not return whole, make it untrusted.
  describe ".thread" do
    def replies(messages, **extra)
      stub_request(:post, "https://slack.com/api/conversations.replies")
        .with(headers: { "Authorization" => "Bearer xoxb-test" }, body: { channel: "C1", ts: "1.1", limit: 20 }.to_json)
        .to_return(body: { ok: true, messages: messages }.merge(extra).to_json)
    end

    def thread = described_class.thread(channel: "C1", thread_ts: "1.1", user: "U1", skip_ts: "1.3")

    before { configure }

    it "reads the people's messages without the one that called the Puck, and marks another person's" do
      replies([ { user: "U2", ts: "1.1", text: "Checkout is down" }, { bot_id: "B1", ts: "1.2", text: "Bot echo" },
                { user: "U1", ts: "1.3", text: "Puck, what now?" } ])
      expect(thread).to eq("text" => "Checkout is down", "untrusted" => true)
    end

    it "trusts a thread only the caller wrote in" do
      replies([ { user: "U1", ts: "1.1", text: "Checkout is down" }, { user: "U1", ts: "1.2", text: "Since 9am" } ])
      expect(thread).to eq("text" => "Checkout is down\nSince 9am", "untrusted" => false)
    end

    it "does not trust a thread Slack returned only in part" do
      replies([ { user: "U1", ts: "1.1", text: "Checkout is down" } ], has_more: true)
      expect(thread).to include("untrusted" => true)
    end

    it "does not trust a thread Slack refused to return" do
      stub_request(:post, "https://slack.com/api/conversations.replies").to_return(body: { ok: false, error: "not_in_channel" }.to_json)
      expect(thread).to eq("text" => "", "untrusted" => true)
    end

    it "calls nothing and does not trust the thread when Slack is not configured" do
      configure(token: nil)
      expect(thread).to eq("text" => "", "untrusted" => true)
      expect(a_request(:post, /slack\.com/)).not_to have_been_made
    end
  end

  # CYRA-1156 — the alert channels post with buttons, edit their message and answer privately.
  describe "alert messages" do
    let(:blocks) { [ { type: "section", text: { type: "mrkdwn", text: "*Down*" } } ] }

    before { configure }

    it "posts a message with blocks and returns where it lives" do
      stub_request(:post, "https://slack.com/api/chat.postMessage")
        .with(body: { channel: "C1", text: "Down", blocks: blocks }.to_json)
        .to_return(body: { ok: true, channel: "C1", ts: "1.5" }.to_json)
      expect(described_class.post_blocks(channel: "C1", text: "Down", blocks: blocks)).to include("ts" => "1.5")
    end

    it "sends the delivery id of a queued alert as message metadata (CYRA-1227)" do
      metadata = { event_type: "closeyourit_alert", event_payload: { delivery_id: "delivery-1" } }
      stub = stub_request(:post, "https://slack.com/api/chat.postMessage")
        .with(body: { channel: "C1", text: "Down", blocks: blocks, metadata: metadata }.to_json)
        .to_return(body: { ok: true, channel: "C1", ts: "1.5" }.to_json)
      described_class.post_blocks(channel: "C1", text: "Down", blocks: blocks, delivery_id: "delivery-1")
      expect(stub).to have_been_requested
    end

    it "edits a message in place" do
      stub = stub_request(:post, "https://slack.com/api/chat.update")
        .with(body: { channel: "C1", ts: "1.5", text: "Down", blocks: blocks }.to_json).to_return(body: { ok: true }.to_json)
      described_class.update(channel: "C1", ts: "1.5", text: "Down", blocks: blocks)
      expect(stub).to have_been_requested
    end

    it "answers only the person who clicked" do
      stub = stub_request(:post, "https://slack.com/api/chat.postEphemeral")
        .with(body: { channel: "C1", user: "U1", text: "No" }.to_json).to_return(body: { ok: true }.to_json)
      described_class.post_ephemeral(channel: "C1", user: "U1", text: "No")
      expect(stub).to have_been_requested
    end
  end

  describe ".thread_history (CYRA-1157)" do
    def page(body, cursor: nil)
      stub_request(:post, "https://slack.com/api/conversations.replies")
        .with(body: { channel: "C1", ts: "1.1", limit: 200, cursor: cursor }.compact.to_json).to_return(body: body.to_json)
    end

    it "follows the next pages when Slack returns fewer messages than asked" do
      configure
      page({ ok: true, has_more: true, messages: [ { ts: "1.1", text: "First" } ], response_metadata: { next_cursor: "c2" } })
      page({ ok: true, has_more: false, messages: [ { ts: "1.2", text: "Later reply" } ], response_metadata: { next_cursor: "" } }, cursor: "c2")
      history = described_class.thread_history(channel: "C1", thread_ts: "1.1")
      expect(history["messages"].pluck("text")).to eq([ "First", "Later reply" ])
      expect(history).to include("complete" => true, "error" => nil)
    end

    # A bot token with channels:history and groups:history reads the threads of the channels the app is a member
    # of (the same call the Puckies make since CYRA-1204). Outside them Slack answers not_in_channel.
    it "reads a channel's thread with the bot token, the one credential the app has" do
      configure
      stub = stub_request(:post, "https://slack.com/api/conversations.replies")
        .with(headers: { "Authorization" => "Bearer xoxb-test" }, body: { channel: "C0PUBLIC", ts: "1.1", limit: 200 }.to_json)
        .to_return(body: { ok: true, messages: [ { ts: "1.1", user: "U2", text: "Checkout is down" } ] }.to_json)
      history = described_class.thread_history(channel: "C0PUBLIC", thread_ts: "1.1")
      expect(stub).to have_been_requested
      expect(history).to include("complete" => true, "error" => nil)
    end

    # Should Slack refuse the bot token for a channel's thread, the optional user token reads it, page after page,
    # only where the app is a member.
    it "reads with the user token when Slack refuses the bot token, in a channel the app is a member of" do
      configure
      allow(ENV).to receive(:[]).with("SLACK_USER_TOKEN").and_return("xoxp-test")
      body = { channel: "C1", ts: "1.1", limit: 200 }.to_json
      refused = stub_request(:post, "https://slack.com/api/conversations.replies").with(headers: { "Authorization" => "Bearer xoxb-test" }, body: body)
                                                                               .to_return(body: { ok: false, error: "not_allowed_token_type" }.to_json)
      stub_request(:post, "https://slack.com/api/conversations.replies").with(headers: { "Authorization" => "Bearer xoxp-test" }, body: body)
                                                                        .to_return(body: { ok: true, has_more: true, messages: [ { ts: "1.1", text: "First" } ],
                                                                                           response_metadata: { next_cursor: "c2" } }.to_json)
      stub_request(:post, "https://slack.com/api/conversations.replies")
        .with(headers: { "Authorization" => "Bearer xoxp-test" }, body: { channel: "C1", ts: "1.1", limit: 200, cursor: "c2" }.to_json)
        .to_return(body: { ok: true, messages: [ { ts: "1.2", text: "Reply" } ] }.to_json)

      history = described_class.thread_history(channel: "C1", thread_ts: "1.1", member: true)
      expect(history["messages"].pluck("text")).to eq([ "First", "Reply" ])
      expect(history).to include("complete" => true, "error" => nil)
      expect(refused).to have_been_requested.once

      expect(described_class.thread_history(channel: "C1", thread_ts: "1.1")).to include("messages" => [], "error" => "not_allowed_token_type")
    end

    it "keeps Slack's refusal when no user token is set" do
      configure
      allow(ENV).to receive(:[]).with("SLACK_USER_TOKEN").and_return(nil)
      page({ ok: false, error: "not_allowed_token_type" })
      expect(described_class.thread_history(channel: "C1", thread_ts: "1.1", member: true)["error"]).to eq("not_allowed_token_type")
    end

    it "says the thread was not read to its end when it goes past the pages or a later page fails" do
      configure
      page({ ok: true, has_more: true, messages: [ { ts: "1.1", text: "First" } ], response_metadata: { next_cursor: "c2" } })
      page({ ok: false, error: "ratelimited" }, cursor: "c2")
      expect(described_class.thread_history(channel: "C1", thread_ts: "1.1"))
        .to include("complete" => false, "error" => nil, "messages" => [ { "ts" => "1.1", "text" => "First" } ])
      expect(described_class.thread_history(channel: "C1", thread_ts: "1.1", pages: 1)).to include("complete" => false, "error" => nil)
    end

    it "names what Slack refused when not even the first page can be read" do
      configure
      page({ ok: false, error: "not_in_channel" })
      expect(described_class.thread_history(channel: "C1", thread_ts: "1.1")).to include("messages" => [], "complete" => false, "error" => "not_in_channel")
    end

    it "reads nothing when Slack is not configured" do
      configure(token: nil)
      expect(described_class.thread_history(channel: "C1", thread_ts: "1.1")["error"]).to eq("unreachable")
      expect(a_request(:post, /slack\.com/)).not_to have_been_made
    end
  end

  describe ".conversation (CYRA-1157)" do
    def info(channel)
      stub_request(:post, "https://slack.com/api/conversations.info").with(body: { channel: "C1" }.to_json)
                                                                     .to_return(body: { ok: true, channel: channel }.to_json)
    end

    it "is public only for a public channel of the company" do
      configure
      info(is_channel: true, is_private: false, is_shared: true, is_org_shared: true)
      expect(described_class.conversation(channel: "C1")).to eq("public" => true, "private" => false, "member" => false)
    end

    it "is private only for a private channel of the company, never for a direct message or a shared channel" do
      configure
      info(is_channel: true, is_private: true)
      expect(described_class.conversation(channel: "C1")).to eq("public" => false, "private" => true, "member" => false)
      info(is_group: true, is_private: true, is_member: true)
      expect(described_class.conversation(channel: "C1")).to include("private" => true, "member" => true)
      [ { is_im: true, is_private: true }, { is_mpim: true, is_private: true }, { is_channel: true, is_private: true, is_ext_shared: true, is_shared: true },
        { is_channel: true, is_private: false } ].each do |channel|
        info(channel)
        expect(described_class.conversation(channel: "C1")["private"]).to be(false), channel.inspect
      end
    end

    it "is not public for a private channel, a direct message or a channel shared with other companies" do
      configure
      [ { is_channel: true, is_private: true }, { is_im: true, is_private: true }, { is_mpim: true, is_private: true },
        { is_channel: true, is_private: false, is_ext_shared: true, is_shared: true },
        { is_channel: true, is_private: false, is_pending_ext_shared: true },
        { is_channel: true, is_private: false, is_shared: true } ].each do |channel|
        info(channel)
        expect(described_class.conversation(channel: "C1")["public"]).to be(false), channel.inspect
      end
    end

    it "takes the strict rule when Slack does not say what the conversation is" do
      configure
      stub_request(:post, "https://slack.com/api/conversations.info").to_return(body: { ok: false, error: "missing_scope" }.to_json)
      expect(described_class.conversation(channel: "C1")).to eq("public" => false, "private" => false, "error" => "missing_scope")
      info(is_channel: true)
      expect(described_class.conversation(channel: "C1")["public"]).to be(false)
    end
  end

  describe ".respond (CYRA-1157)" do
    it "answers only the person who acted, through Slack's response address" do
      stub_request(:post, "https://hooks.slack.com/actions/T1/1/abc")
        .with(body: { response_type: "ephemeral", replace_original: true, text: "Done" }.to_json).to_return(body: "ok")
      expect(described_class.respond(response_url: "https://hooks.slack.com/actions/T1/1/abc", text: "Done", replace: true)).to be(true)
    end

    it "calls no address outside Slack" do
      expect(described_class.respond(response_url: "https://evil.example/hook", text: "Done")).to be(false)
      expect(described_class.respond(response_url: "http://hooks.slack.com/actions/1", text: "Done")).to be(false)
      expect(a_request(:post, /./)).not_to have_been_made
    end
  end

  describe ".ticket_choice (CYRA-1157)" do
    it "reads back only the values it signed" do
      value = described_class.ticket_choice("user" => "U1", "project" => "p1")
      expect(described_class.read_ticket_choice(value)).to eq("user" => "U1", "project" => "p1")
      expect(described_class.read_ticket_choice("#{value}x")).to be_nil
    end
  end
end
