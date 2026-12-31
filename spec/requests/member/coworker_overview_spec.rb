# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Coworkers overview", type: :request do
  include_context "with a goal on a paired Mac"

  let(:password) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) do
    create(:account, password:, password_confirmation: password).tap { |person| create(:membership, organization:, account: person, role: :owner) }
  end

  before { post login_path, params: { email: account.email, password: } }

  def overview(**params)
    allow_n_plus_one { get member_coworker_overview_path(**params) }
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def count(page, state) = page.at_css(%([data-test="overview-#{state}"])).text[/\d+|—/]
  def rows(page) = page.css('[data-test="overview-row"]').map { |row| row.text.squish }

  def start(task, status: "working", **attributes)
    allow_n_plus_one do
      task.update!(status: status == "working" ? "working" : task.status)
      task.attempts.create!({ id: SecureRandom.uuid, puck_id: teo.id, device_id: device.id, status:, expires_at: 1.minute.from_now,
                              finished_at: (Time.current unless status == "working") }.merge(attributes))
    end
  end

  it "does not count a task that waits for an answer as ready, and names who can answer" do
    approve("Form", "Mail")
    form, mail = tasks
    form.update!(status: "blocked", waits_for: "owner", puck: teo)
    start(form, status: "blocked", note: "Which address?")
    mail.update!(puck: teo)

    page = overview(state: "waiting")
    expect([ count(page, "ready"), count(page, "waiting") ]).to eq(%w[0 2])
    expect(rows(page)).to contain_exactly(include("Form", "Which address?", I18n.t("member.coworker_overview.who.owner")),
                                          include("Mail", "Form", I18n.t("member.coworker_overview.who.owner")))
    expect(page.css('[data-test="overview-row"] a').map { |link| link["href"] }).to all(eq(member_coworker_chat_path(channel: "director")))
  end

  it "separates ready, running and verified work from what nobody can confirm" do
    approve("Ready", "Running", "Silent", "Proven", "Unproven", chain: false)
    ready, running, silent, proven, unproven = tasks
    [ ready, running, silent, proven, unproven ].each { |task| task.update!(puck: teo) }
    start(running)
    silent.update!(status: "working")
    start(proven, status: "delivered", evidence: { "tests" => "passed" })
    [ proven, unproven ].each { |task| task.update!(status: "done") }

    page = overview
    expect(%w[ready working verified unknown].map { |state| count(page, state) }).to eq(%w[1 1 1 2])
    expect(rows(overview(state: "unknown"))).to contain_exactly(include("Silent"), include("Unproven"))
    expect(rows(overview(state: "verified"))).to contain_exactly(include("Proven", "Teo"))
  end

  it "counts the person's answers and says that releases are not known" do
    approve("Form")
    allow_n_plus_one do
      tasks.first.events.create!(kind: "reopened", note: "Use the public address")
      tasks.first.events.create!(kind: "assigned", actor_puck_id: lead.id, puck_id: teo.id)
    end
    page = overview
    expect(count(page, "interventions")).to eq("1")
    expect(count(page, "releases")).to eq("—")
    expect(page.at_css('[data-test="overview-gaps"]').text).to include(I18n.t("member.coworker_overview.gaps.releases"))
  end

  it "does not call running a task whose Mac stopped answering" do
    approve("Form")
    start(tasks.first, expires_at: 1.minute.ago)
    page = overview
    expect([ count(page, "working"), count(page, "unknown") ]).to eq(%w[0 1])
    expect(rows(page).first).to include(I18n.t("member.coworker_overview.reasons.silent"))
  end

  it "does not call ready a task left open in a closed goal" do
    approve("Form")
    tasks.first.update!(puck: teo)
    Coworkers::Goal.update_all(status: "stopped")
    page = overview
    expect([ count(page, "ready"), count(page, "unknown") ]).to eq(%w[0 1])
  end

  it "keeps showing old work that is still open" do
    approve("Stuck")
    Coworkers::Goal.update_all(decided_at: 90.days.ago)
    expect(rows(overview)).to contain_exactly(include("Stuck"))
  end

  it "limits finished goals to the chosen days, and every number to the chosen team" do
    approve("Old")
    Coworkers::Goal.update_all(decided_at: 10.days.ago, status: "completed")
    expect(rows(overview)).to be_empty
    expect(rows(overview(days: "30")).size).to eq(1)
    other = manage(:create, name: "LegalBloom")
    expect(rows(overview(days: "30", team_id: other.id))).to be_empty
  end

  it "counts work that waits for an approval apart" do
    Coworkers::Goals::Propose.call(account:, organization:, title: "Later", outcome: "Later works", tasks: [
      { "title" => "Later", "outcome" => "Works", "team" => "Clubbel", "project" => "CLUB", "folder" => "app", "after" => [] }
    ])
    page = overview
    expect(count(page, "proposed")).to eq("1")
    expect(count(page, "ready")).to eq("0")
  end

  it "hides goals of other people" do
    approve("Private")
    Coworkers::Goal.update_all(account_id: create(:membership, organization:, role: :admin).account_id)
    expect(rows(overview)).to be_empty
  end

  it "says when the Mac is not connected" do
    device.update!(last_seen_at: 1.hour.ago)
    expect(overview.at_css('[data-test="overview-gaps"]').text).to include(I18n.t("member.coworker_overview.gaps.mac"))
    device.update!(last_seen_at: Time.current)
    expect(overview.at_css('[data-test="overview-gaps"]').text).not_to include(I18n.t("member.coworker_overview.gaps.mac"))
  end

  it "is not reachable from another host" do
    host! "app.example.com"
    get member_coworker_overview_path
    expect(response).not_to have_http_status(:ok)
  end

  it "finds a task by title, ticket or Puck" do
    approve("Form", "Mail", chain: false)
    form, mail = tasks
    form.update!(puck: teo)
    expect(rows(overview(q: "fOrM")).sole).to include("Form")
    expect(rows(overview(q: "teo")).sole).to include("Form")
    expect(rows(overview(q: code(mail))).sole).to include("Mail")
    expect(rows(overview(q: "nothing like this"))).to be_empty
  end

  it "says when the Puck of a task was suspended, and who holds the one before" do
    approve("Form", "Mail")
    form, mail = tasks
    [ form, mail ].each { |task| task.update!(puck: teo, waits_for: nil) }
    expect(rows(overview(state: "waiting")).sole).to include("Mail", "Teo")
    teo.update!(role_enabled: false)
    expect(rows(overview(state: "waiting"))).to include(a_string_including("Form", I18n.t("member.coworker_overview.reasons.suspended", name: "Teo")))
  end

  it "shows a delivery waiting for a judge" do
    approve("Form")
    form = tasks.sole
    form.update!(puck: teo, status: "delivered", waits_for: "director")
    start(form, status: "delivered", evidence: { "tests" => "passed" })
    expect(rows(overview(state: "waiting")).sole).to include("Form", I18n.t("member.coworker_overview.who.director"))
  end
end
