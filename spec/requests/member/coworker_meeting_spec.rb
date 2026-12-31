# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Daily meeting of the local teams", type: :request do
  include_context "with a goal on a paired Mac"
  include ActiveSupport::Testing::TimeHelpers

  let(:password) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) do
    create(:account, password:, password_confirmation: password).tap { |person| create(:membership, organization:, account: person, role: :owner) }
  end
  let(:rome) { ActiveSupport::TimeZone["Europe/Rome"] }

  before { post login_path, params: { email: account.email, password: } }

  def page(**params)
    allow_n_plus_one { get member_coworker_meeting_path(**params) }
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def turn_on(**fields)
    patch member_coworker_meeting_path, params: { plan: { hour: 9, minute: 0, time_zone: "Europe/Rome", paused: "0", **fields } }
    Coworkers::MeetingPlan.sole
  end

  def tick(online: true)
    device.update!(last_seen_at: online ? Time.current : 1.hour.ago)
    allow_n_plus_one { Coworkers::TickJob.perform_now }
  end

  it "stays off until the person chooses an hour, then can be moved and turned off" do
    expect(page.at_css('[data-test="meeting-empty"]')).to be_present
    expect(Coworkers::MeetingPlan.count).to eq(0)
    turn_on
    expect(page.at_css('[data-test="meeting-header"]').text).to include("09:00", "Europe/Rome")
    expect(turn_on(hour: 18).next_run_at.in_time_zone(rome).hour).to eq(18)
    turn_on(paused: "1")
    travel(2.days) { tick }
    expect(Coworkers::Meeting.count).to eq(0)
    turn_on(hour: 99)
    expect(flash[:alert]).to eq(I18n.t("member.coworker_meeting.invalid"))
  end

  it "writes one updated summary after the Mac was away for days" do
    plan = turn_on
    first = plan.next_run_at
    travel_to(first + 3.days + 1.hour) { tick(online: false) }
    expect(Coworkers::Meeting.count).to eq(0)

    travel_to(first + 3.days + 2.hours) do
      2.times { tick }
      expect(Coworkers::Meeting.sole).to have_attributes(scheduled_at: first, covers_to: Time.current, synced_at: Time.current)
      expect(plan.reload.next_run_at).to be_within(1.day).of(Time.current).and(be > Time.current)
    end
  end

  it "says that the summary waits for the Mac" do
    plan = turn_on
    device.update!(last_seen_at: nil)
    plan.update_columns(next_run_at: 1.hour.ago)
    expect(page.at_css('[data-test="meeting-held"]')).to be_present
  end

  it "keeps the hour when the clocks change" do
    plan = Coworkers::MeetingPlan.new(hour: 9, minute: 0, time_zone: "Europe/Rome")
    before = rome.local(2027, 3, 27, 9)
    expect(plan.next_after(before)).to eq(rome.local(2027, 3, 28, 9))
    expect(plan.next_after(before) - before).to eq(23.hours)
    night = Coworkers::MeetingPlan.new(hour: 2, minute: 30, time_zone: "Europe/Rome")
    slots = 3.times.inject([ rome.local(2027, 10, 30, 0) ]) { |all, _| all << night.next_after(all.last) }.drop(1)
    expect(slots.map(&:to_date)).to eq([ Date.new(2027, 10, 30), Date.new(2027, 10, 31), Date.new(2027, 11, 1) ])
  end

  it "reports both teams with proof, and sends each decision where it can be answered" do
    other = manage(:create, name: "LegalBloom")
    manage(:link, team_id: other.id, project_id: project.id)
    approve("Form", "Mail", chain: false)
    form, mail = tasks
    form.update!(status: "blocked", waits_for: "owner", puck: teo)
    mail.update!(status: "done", puck: teo)
    mail.attempts.create!(id: SecureRandom.uuid, puck_id: teo.id, device_id: device.id, status: "delivered", evidence: { "tests" => "passed" },
                          expires_at: Time.current, finished_at: Time.current)
    plan = turn_on
    plan.update_columns(next_run_at: 1.minute.ago)
    tick

    content = page
    decision = content.at_css('[data-test="meeting-decisions"] [data-test="meeting-line"]')
    expect(decision.text).to include("Form")
    expect(decision.at_css("a")["href"]).to eq(member_coworker_chat_path(channel: "director"))
    clubbel, legal = content.css('[data-test="meeting-team"]').to_a
    expect(clubbel.text).to include("Clubbel", "Mail", I18n.t("member.coworker_overview.proof"))
    expect(clubbel.at_css("a")["href"]).to eq(member_ticket_path(Ticketing::Ticket.find(mail.ticket_id)))
    expect(legal.text).to include("LegalBloom", I18n.t("member.coworker_meeting.no_news"))
  end

  it "covers only what happened after the previous summary" do
    approve("Form")
    plan = turn_on
    plan.update_columns(next_run_at: 1.minute.ago)
    tick
    expect(Coworkers::Meeting.last.lines.size).to eq(1)
    travel_to(plan.reload.next_run_at + 1.minute) { tick }
    expect(Coworkers::Meeting.order(:scheduled_at).last.lines).to eq([])
  end

  it "shows nothing of a project the reader can no longer open, and stops for who left" do
    approve("Secret")
    plan = turn_on
    plan.update_columns(next_run_at: 1.minute.ago)
    tick
    allow_any_instance_of(Authorization::VisibleScope).to receive(:projects).and_return(Projects::Project.none)
    expect(page.text).not_to include("Secret")

    plan.reload.update_columns(next_run_at: 1.minute.ago)
    Connections::Membership.where(account:).delete_all
    tick
    expect(plan.reload).to be_paused
    expect(Coworkers::Meeting.count).to eq(1)
  end
end
