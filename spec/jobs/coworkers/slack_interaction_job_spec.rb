require "rails_helper"

RSpec.describe Coworkers::SlackInteractionJob do
  let(:organization) { create(:organization) }
  let(:account) { create(:account).tap { |a| create(:membership, account: a, organization: organization) } }
  let!(:rails_project) { create(:project, organization: organization, key: "CYRA", name: "CloseYourIt Rails") }
  let!(:shop) { create(:project, organization: organization, key: "SHOP", name: "Storefront") }
  let!(:hidden) { create(:project, organization: organization, key: "SECR", name: "Payroll") }
  let(:response_url) { "https://hooks.slack.com/actions/T1/1/abc" }
  let(:responses) { [] }
  let(:source) { "https://acme.slack.com/archives/C1/p15?thread_ts=1.1" }

  before do
    create(:ticket_status, organization: organization, code: "open", category: :open)
    create(:ticket_priority, organization: organization, code: "medium")
    [ rails_project, shop ].each { |project| create(:project_membership, account: account, project: project) }
    create(:github_repository, project: rails_project, full_name: "bussolabs/closeyourit-rails")
    create(:github_repository, project: hidden, full_name: "bussolabs/payroll")
    Coworkers::SlackLink.create!(slack_team_id: "T1", slack_user_id: "U1", account: account, organization: organization)
    allow(Coworkers::Slack).to receive_messages(post: { "ok" => true }, conversation: { "public" => true })
    allow(Coworkers::Slack).to receive(:respond) { |**args| responses << args }
  end

  def tr(key, **args) = I18n.t("member.coworkers.slack.ticket.#{key}", locale: account.effective_locale, **args)

  def thread(messages, complete: true, error: nil)
    @thread = true
    allow(Coworkers::Slack).to receive(:thread_history).with(hash_including(channel: "C1", thread_ts: "1.1"))
                                                       .and_return("messages" => messages, "complete" => complete, "error" => error)
  end

  def said(text, ts:, user: "U1") = { "ts" => ts, "user" => user, "text" => text }

  # Unless the test gives the thread, it holds only the chosen message.
  def shortcut(user: "U1", text: "Checkout is down", trigger: "13.1", author: "U1")
    thread([ said(text, ts: "1.5", user: author) ]) unless @thread
    { "type" => "message_action", "callback_id" => "create_ticket", "trigger_id" => trigger, "team" => { "id" => "T1", "domain" => "acme" },
      "user" => { "id" => user }, "channel" => { "id" => "C1" },
      "message" => { "ts" => "1.5", "thread_ts" => "1.1", "text" => text, "user" => author }, "response_url" => response_url }
  end

  def click(button, user: "U1")
    { "type" => "block_actions", "team" => { "id" => "T1", "domain" => "acme" }, "user" => { "id" => user },
      "actions" => [ { "action_id" => button[:action_id], "value" => button[:value] } ], "response_url" => response_url }
  end

  def offered_buttons
    blocks = responses.reverse.find { |args| args[:blocks] }.fetch(:blocks)
    blocks.select { |block| block[:type] == "actions" }.flat_map { |block| block[:elements] }
  end

  # AC-1, AC-3, AC-5
  it "creates the ticket in the project the public thread links to, and posts its link in the thread" do
    thread([ said("Checkout is down <@U9>", ts: "1.1", user: "U2"), said("See <https://github.com/bussolabs/closeyourit-rails/pull/3|the PR>", ts: "1.5") ])
    described_class.perform_now(shortcut)

    ticket = Ticketing::Ticket.sole
    expect(ticket).to have_attributes(project_id: rails_project.id, title: "Checkout is down", kind: "bug", origin: "slack")
    expect(ticket.description).to eq("Checkout is down\n\nSee the PR (https://github.com/bussolabs/closeyourit-rails/pull/3)\n\n" + tr("source", url: source))
    expect(Coworkers::Slack).to have_received(:post).with(channel: "C1", thread_ts: "1.1", text: a_string_including(ticket.code))
    expect(responses.sole).to include(text: a_string_including(ticket.code), replace: false)
  end

  it "counts a Slack ticket as text from outside the team" do
    described_class.perform_now(shortcut(text: "SHOP checkout fails"))
    expect(Ticketing::Ticket.sole.team_authored?).to be(false)
  end

  it "recognizes the project by key or name when no repository is linked" do
    described_class.perform_now(shortcut(text: "The storefront search is slow"))
    expect(Ticketing::Ticket.sole.project_id).to eq(shop.id)
  end

  # AC-2
  it "offers only the visible projects when the conversation names none, and a click creates the ticket there" do
    described_class.perform_now(shortcut(text: "Something broke"))
    expect(Ticketing::Ticket.count).to eq(0)
    buttons = offered_buttons
    expect(buttons.map { |button| button[:text][:text] }).to eq([ "CYRA · CloseYourIt Rails", "SHOP · Storefront" ])

    described_class.perform_now(click(buttons.last))
    ticket = Ticketing::Ticket.sole
    expect(ticket).to have_attributes(project_id: shop.id, title: "Something broke")
    expect(ticket.description).to eq("Something broke\n\n" + tr("source", url: source))
    expect(Coworkers::Slack).to have_received(:post).with(channel: "C1", thread_ts: "1.1", text: a_string_including(ticket.code))
    expect(Coworkers::Slack).to have_received(:respond).with(hash_including(replace: true, text: a_string_including(ticket.code)))
  end

  it "never puts the conversation in a button, and reads it again on the click" do
    thread([ said("Login fails after the secret update", ts: "1.1") ])
    described_class.perform_now(shortcut(text: "Login fails after the secret update"))
    values = offered_buttons.map { |button| button[:value] }
    choices = values.map { |value| Coworkers::Slack.read_ticket_choice(value).values.join(" ") }
    expect(choices).to all(satisfy { |choice| !choice.include?("Login") && !choice.include?("secret") })

    thread([ said("Login fails after the secret update", ts: "1.1"), said("Same here, since this morning", ts: "1.5") ])
    described_class.perform_now(click(offered_buttons.first))
    expect(Ticketing::Ticket.sole.description).to start_with("Login fails after the secret update\n\nSame here, since this morning\n\n")
  end

  def private_thread
    allow(Coworkers::Slack).to receive(:conversation).with(channel: "C1").and_return("public" => false, "private" => true)
    thread([ said("Salary file for Anna is wrong", ts: "1.1", user: "U2"), said("SHOP export breaks on the salary file", ts: "1.5"),
             said("Anna's IBAN is IT00X", ts: "1.6", user: "U2") ])
  end

  # AC-6
  it "copies only the creator's messages from a private channel when other people read the project, saying how many are missing and where" do
    create(:project_membership, account: create(:account).tap { |a| create(:membership, account: a, organization: organization) }, project: shop)
    private_thread
    described_class.perform_now(shortcut)

    description = Ticketing::Ticket.sole.description
    expect(description).not_to include("Anna")
    expect(description).to start_with("SHOP export breaks on the salary file\n\n")
    expect(description).to include(tr("missing", reasons: tr("missing_readers", count: 2)), tr("source", url: source))
  end

  it "counts an owner of the organization as another reader of the project" do
    create(:membership, account: create(:account), organization: organization, role: :owner)
    private_thread
    described_class.perform_now(shortcut)
    expect(Ticketing::Ticket.sole.description).not_to include("Anna")
  end

  it "copies everyone's messages from a private channel when only the creator reads the project" do
    private_thread
    described_class.perform_now(shortcut)

    description = Ticketing::Ticket.sole.description
    expect(description).to start_with("Salary file for Anna is wrong\n\nSHOP export breaks on the salary file\n\nAnna's IBAN is IT00X\n\n")
    expect(description).not_to include(tr("missing_readers", count: 2))
  end

  it "decides on the click with the project picked: only the creator's messages when someone else reads it" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    create(:project_membership, account: create(:account).tap { |a| create(:membership, account: a, organization: organization) }, project: shop)
    allow(Coworkers::Slack).to receive(:conversation).with(channel: "C1").and_return("public" => false, "private" => true)
    thread([ said("Anna's salary file", ts: "1.1", user: "U2"), said("Something broke", ts: "1.5") ])
    described_class.perform_now(shortcut(text: "Something broke"))

    described_class.perform_now(click(offered_buttons.last))
    expect(Ticketing::Ticket.sole).to have_attributes(project_id: shop.id, title: "Something broke")
    expect(Ticketing::Ticket.sole.description).not_to include("Anna")
  end

  it "copies only the creator's messages from a direct message, even when only the creator reads the project" do
    allow(Coworkers::Slack).to receive(:conversation).with(channel: "C1").and_return("public" => false, "private" => false)
    thread([ said("Anna's salary file", ts: "1.1", user: "U2"), said("SHOP export breaks", ts: "1.5") ])
    described_class.perform_now(shortcut)

    description = Ticketing::Ticket.sole.description
    expect(description).not_to include("Anna")
    expect(description).to include(tr("missing_others", count: 1))
  end

  # AC-6, R-2, R-4
  it "takes the strict rule when Slack does not say which conversation it is, and tells the person which permission is missing" do
    allow(Coworkers::Slack).to receive(:conversation).with(channel: "C1").and_return("public" => false, "error" => "missing_scope")
    thread([ said("Salary file for Anna is wrong", ts: "1.1", user: "U2"), said("SHOP export breaks on the salary file", ts: "1.5") ])
    described_class.perform_now(shortcut)

    description = Ticketing::Ticket.sole.description
    expect(description).not_to include("Anna")
    line = tr("missing", reasons: tr("missing_unverified", count: 1))
    expect(description).to include(line)
    expect(responses.sole[:text]).to include(line, tr("unverified", error: "missing_scope"))
  end

  # AC-7
  it "copies 20 messages of a 30-message thread, and both the ticket and the private reply say 10 are missing" do
    thread((1..30).map { |index| said("SHOP message #{index}", ts: "1.#{index.to_s.rjust(2, '0')}") })
    payload = shortcut
    payload["message"]["ts"] = "1.15"
    described_class.perform_now(payload)

    description = Ticketing::Ticket.sole.description
    copied = description.scan(/SHOP message (\d+)/).flatten.map(&:to_i)
    expect(copied).to eq([ 1, *12..30 ])
    line = tr("missing", reasons: tr("missing_limit", count: 10))
    expect(description).to include(line)
    expect(responses.sole[:text]).to include(line)
  end

  it "recognizes the project from a repository link in a message the excerpt leaves out" do
    texts = (1..30).map { |index| "Message #{index}" }
    texts[1] = "See <https://github.com/bussolabs/closeyourit-rails/issues/7>"
    thread(texts.each_with_index.map { |text, index| said(text, ts: "1.#{(index + 1).to_s.rjust(2, '0')}") })
    payload = shortcut
    payload["message"]["ts"] = "1.15"
    described_class.perform_now(payload)

    ticket = Ticketing::Ticket.sole
    expect(ticket.project_id).to eq(rails_project.id)
    expect(ticket.description).not_to include("closeyourit-rails/issues/7")
  end

  it "keeps the chosen message in the ticket when the first one is longer than a ticket, and says the first was cut" do
    thread([ said("SHOP #{'log line ' * 700}", ts: "1.1", user: "U2"), said("The chosen report", ts: "1.5") ])
    described_class.perform_now(shortcut)

    description = Ticketing::Ticket.sole.description
    expect(description.length).to be <= Ticketing::Constants::DESCRIPTION_MAX_CHARS
    expect(description).to include("The chosen report", tr("missing", reasons: tr("missing_cut", count: 1)), tr("source", url: source))
  end

  # AC-4
  it "rechecks access on the click: a project no longer visible opens nothing, without spending the button" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    described_class.perform_now(shortcut(text: "Something broke"))
    button = offered_buttons.last
    Connections::ProjectMembership.where(account: account, project: shop).delete_all
    described_class.perform_now(click(button))
    expect(Ticketing::Ticket.count).to eq(0)
    expect(Coworkers::Slack).to have_received(:respond).with(hash_including(text: tr("project_gone")))

    create(:project_membership, account: account, project: shop)
    described_class.perform_now(click(button))
    expect(Ticketing::Ticket.sole).to have_attributes(project_id: shop.id, title: "Something broke")
  end

  it "never uses a project the person cannot see, even when the thread links its repository" do
    described_class.perform_now(shortcut(text: "Broken: https://github.com/bussolabs/payroll"))
    expect(Ticketing::Ticket.count).to eq(0)
    expect(offered_buttons.map { |button| button[:text][:text] }).not_to include(a_string_including("SECR"))
  end

  # AC-8
  it "tells only an unlinked person how to link, and creates nothing" do
    described_class.perform_now(shortcut(user: "U7"))
    expect(Ticketing::Ticket.count).to eq(0)
    expect(Coworkers::Slack).to have_received(:respond).with(response_url: response_url, text: I18n.t("member.coworkers.slack.ticket.link_first"),
                                                             blocks: nil, replace: false)
    expect(Coworkers::Slack).not_to have_received(:post)
  end

  it "creates nothing for a linked person who left the organization or whose organization is suspended" do
    Connections::Membership.where(account: account, organization: organization).delete_all
    described_class.perform_now(shortcut(text: "CYRA is down"))
    create(:membership, account: account, organization: organization)
    organization.update!(suspended_at: Time.current)
    described_class.perform_now(shortcut(text: "CYRA is down"))

    expect(Ticketing::Ticket.count).to eq(0)
    expect(Coworkers::Slack).to have_received(:respond).with(hash_including(text: tr("not_member"))).twice
  end

  it "uses the chosen message when the app cannot read the thread, also on the click, and says what the app is missing" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(Coworkers::Slack).to receive(:conversation).and_return("public" => false, "error" => "missing_scope")
    thread([], complete: false, error: "not_in_channel")
    described_class.perform_now(shortcut(text: "Something broke"))
    expect(responses.last[:text]).to include(tr("unreadable", error: "not_in_channel"))

    described_class.perform_now(click(offered_buttons.first))
    expect(Ticketing::Ticket.sole.description).to start_with("Something broke\n\n")
    expect(responses.last[:text]).to include(tr("unreadable", error: "not_in_channel"), tr("missing_unread"))
  end

  it "creates nothing from someone else's message when the conversation is not public" do
    allow(Coworkers::Slack).to receive(:conversation).and_return("public" => false)
    thread([ said("SHOP is down", ts: "1.5", user: "U2") ])
    described_class.perform_now(shortcut(text: "SHOP is down", author: "U2"))
    expect(Ticketing::Ticket.count).to eq(0)
    expect(responses.sole[:text]).to eq(tr("nothing"))
  end

  it "sends the link only to the person when the app is not in the conversation" do
    allow(Coworkers::Slack).to receive(:post).and_return({ "ok" => false, "error" => "not_in_channel" })
    described_class.perform_now(shortcut(text: "SHOP checkout fails"))
    expect(responses.sole[:text]).to include(Ticketing::Ticket.sole.code, tr("not_in_thread"))
  end

  it "lets the same button work again when the ticket could not be created" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    described_class.perform_now(shortcut(text: "Something broke"))
    button = offered_buttons.first
    attempts = 0
    allow(Coworkers::SlackTicket).to receive(:call).and_wrap_original do |original, **args|
      attempts += 1
      raise ActiveRecord::ConnectionTimeoutError, "busy" if attempts == 1

      original.call(**args)
    end

    # The pool timeout is transient: ApplicationJob schedules a retry, which must find the button usable.
    expect { described_class.perform_now(click(button)) }.to have_enqueued_job(described_class)
    expect(Ticketing::Ticket.count).to eq(0)
    described_class.perform_now(click(button))
    expect(Ticketing::Ticket.sole.title).to eq("Something broke")
  end

  it "ignores a click by someone else, a forged value and the same click twice" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    Coworkers::SlackLink.create!(slack_team_id: "T1", slack_user_id: "U2", account: account, organization: organization)
    described_class.perform_now(shortcut(text: "Something broke"))
    button = offered_buttons.first

    described_class.perform_now(click(button, user: "U2"))
    described_class.perform_now(click(button.merge(value: "forged")))
    expect(Ticketing::Ticket.count).to eq(0)
    2.times { described_class.perform_now(click(button)) }
    expect(Ticketing::Ticket.count).to eq(1)
  end

  it "opens one ticket per shortcut, even when two different buttons of the same offer are clicked" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    described_class.perform_now(shortcut(text: "Something broke"))
    first, last = offered_buttons.values_at(0, -1)

    described_class.perform_now(click(last))
    described_class.perform_now(click(first))
    expect(Ticketing::Ticket.sole.project_id).to eq(shop.id)
  end

  it "opens the recognized ticket once when Slack delivers the same shortcut again, and again on a new shortcut" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    2.times { described_class.perform_now(shortcut(text: "SHOP checkout fails")) }
    expect(Ticketing::Ticket.count).to eq(1)

    described_class.perform_now(shortcut(text: "SHOP checkout fails", trigger: "14.2"))
    expect(Ticketing::Ticket.count).to eq(2)
  end

  it "keeps the request spent when the link fails after the ticket exists, so a retry opens nothing more" do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    allow(Coworkers::Slack).to receive(:post).and_raise(IOError, "closed")
    2.times { described_class.perform_now(shortcut(text: "SHOP checkout fails")) }
    expect(Ticketing::Ticket.sole.project_id).to eq(shop.id)
  end

  it "ignores other shortcuts" do
    described_class.perform_now(shortcut.merge("callback_id" => "other"))
    expect(Coworkers::Slack).not_to have_received(:respond)
  end
end
