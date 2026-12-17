# frozen_string_literal: true

require "rails_helper"

# CYAG-25 — the machine page lists the TCP ports the agent sees listening, marks the ones that
# stopped, and turns a port into a prefilled uptime monitor with one click.
RSpec.describe "Member::Monitoring::Servers — listening ports", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let(:project) do
    create(:project, organization: org).tap do |p|
      p.project_platforms.create!(platform: create(:platform, :uptime_capable, organization: org))
    end
  end
  let(:host) do
    create(:server_host, organization: org, name: "web-01", hostname: "web-01.example.com",
           status: :up, last_seen_at: Time.current,
           listening_ports: [ { "a" => "0.0.0.0", "p" => 443, "n" => "caddy" },
                              { "a" => "0.0.0.0", "p" => 5432, "c" => "postgres" },
                              { "a" => "127.0.0.1", "p" => 6379, "n" => "redis-server" } ],
           gone_ports: [ { "a" => "0.0.0.0", "p" => 80, "n" => "caddy", "since" => 1.hour.ago.utc.iso8601 } ])
  end

  before do
    create(:membership, account: owner, organization: org, role: :owner)
    post login_path, params: { email: owner.email, password: "Secret123!" }
  end

  def doc = Nokogiri::HTML(response.body)

  it "shows each listening port with its program or container, and the gone ones" do
    get member_monitoring_server_path(host, tab: "workloads")

    rows = doc.css("[data-test='server-port-row']").map(&:text).map(&:squish)
    expect(rows.size).to eq(3)
    expect(rows[0]).to include("443", "caddy")
    expect(rows[1]).to include("5432", "postgres")
    gone = doc.css("[data-test='server-port-gone-row']").map(&:text).map(&:squish)
    expect(gone.size).to eq(1)
    expect(gone.first).to include("80", I18n.t("member.servers.show.ports_gone"))
  end

  it "offers a prefilled monitor for an exposed port, not for a loopback one" do
    project
    get member_monitoring_server_path(host, tab: "workloads")

    links = doc.css("[data-test='server-port-monitor']").map { |link| link["href"] }
    expect(links.size).to eq(2)
    expect(links).to include(a_string_including("check_type=http", "url=https%3A%2F%2Fweb-01.example.com"))
    expect(links).to include(a_string_including("check_type=tcp", "host=web-01.example.com", "port=5432"))
  end

  it "says the agent does not report ports yet when nothing was ever collected" do
    host.update!(listening_ports: nil, gone_ports: [])
    get member_monitoring_server_path(host, tab: "workloads")

    expect(doc.at_css("[data-test='server-ports-empty']")).to be_present
    expect(doc.css("[data-test='server-port-row']")).to be_empty
  end

  it "opens the monitor form already filled from the port" do
    project
    get new_member_monitoring_monitor_path, params: { check_type: "tcp", host: "web-01.example.com", port: 5432 }

    expect(response).to have_http_status(:ok)
    expect(doc.at_css("input[name='host']")["value"]).to eq("web-01.example.com")
    expect(doc.at_css("input[name='port']")["value"]).to eq("5432")
  end
end
