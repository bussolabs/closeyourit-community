# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Director and teams in the local office", type: :request do
  include_context "with a goal on a paired Mac"

  let(:password) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) do
    create(:account, password:, password_confirmation: password).tap { |person| create(:membership, organization:, account: person, role: :owner) }
  end

  before { post login_path, params: { email: account.email, password: } }

  def office(**params)
    allow_n_plus_one { get member_coworker_office_path(**params) }
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def people(page) = JSON.parse(page.at_css("[data-test='coworkers-office']")["data-coworker-office-puckies-value"])
  def card(page, id) = page.at_css("[data-test='coworkers-office-puck-#{id}']")

  def work(task, expires_at: 1.minute.from_now)
    task.update!(status: "working", puck: teo)
    task.attempts.create!(id: SecureRandom.uuid, puck_id: teo.id, device_id: device.id, expires_at:)
  end

  it "seats the director first, then every colleague, each opening its own chat" do
    page = office
    expect(people(page).map { |person| person["name"] }).to eq([ I18n.t("member.coworker_chat.director"), "Ada", "Teo" ])
    { "director" => "director", teo.id => "puck-#{teo.id}" }.each do |id, channel|
      expect(card(page, id).at_css("[data-test='coworkers-office-open-chat']")["href"]).to eq(member_coworker_chat_path(channel:))
    end
  end

  it "shows only work the Mac is really doing" do
    approve("Form")
    work(tasks.first)
    page = office
    expect(people(page).to_h { |person| person.values_at("name", "busy") }).to include("Teo" => true, "Ada" => false)
    expect(card(page, teo.id).text).to include("Form", "Clubbel", I18n.t("member.coworkers.office_crew.working"))

    Coworkers::TaskAttempt.update_all(expires_at: 1.minute.ago)
    page = office
    expect(people(page).find { |person| person["name"] == "Teo" }["busy"]).to be(false)
    expect(card(page, teo.id).text).to include(I18n.t("member.coworkers.office_crew.unknown"))
  end

  it "says when somebody waits for an answer" do
    approve("Form")
    tasks.first.update!(status: "blocked", waits_for: "owner", puck: teo)
    expect(card(office, teo.id).text).to include(I18n.t("member.coworkers.office_crew.waiting"))
  end

  it "keeps the same look for a colleague and a fixed one for the director" do
    first, second = Array.new(2) { people(office).to_h { |person| person.values_at("name", "mascot") } }
    expect(first).to eq(second)
    expect(first.values).to all(match(/\A(0[1-9]|1\d|20)\z/))
    expect(first.values.first).to eq("19")
    expect(first.values.drop(1)).not_to include("19")
  end

  it "offers the same people as a list, without the scene" do
    page = office(view: "list")
    expect(page.at_css("[data-controller='coworker-office']")).to be_nil
    rows = page.css("[data-test='office-row']")
    expect(rows.map { |row| row.at_css("a")["href"] }).to eq(%W[director puck-#{lead.id} puck-#{teo.id}].map { |channel| member_coworker_chat_path(channel:) })
    expect(rows.last.text).to include("Teo", "Clubbel", I18n.t("member.coworkers.office_crew.idle"))
  end

  it "reaches every team and this Mac from the menu" do
    menu = office.at_css('[data-test="coworkers-sidebar"]')
    expect(menu.at_css('[data-test="coworkers-favorites"] a')["href"]).to eq(member_coworker_chat_path(channel: "director"))
    links = menu.css("a").map { |link| link["href"] }
    expect(links).to include(member_coworker_hierarchy_path(team_id: team.id), member_coworker_mac_controls_path)
  end

  it "leads from a team to its work and its chat" do
    allow_n_plus_one { get member_coworker_hierarchy_path(team_id: team.id) }
    links = Nokogiri::HTML(response.body).at_css('[data-test="hierarchy-header"]').css("a").map { |link| link["href"] }
    expect(links).to include(member_coworker_overview_path(team_id: team.id), member_coworker_knowledge_path(team_id: team.id),
                             member_coworker_chat_path(channel: "team-#{team.id}"))
  end
end
