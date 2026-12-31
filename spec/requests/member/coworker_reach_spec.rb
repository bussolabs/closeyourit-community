require "rails_helper"

RSpec.describe "Member coworker apps, sites, screen and computers", type: :request do
  let(:account) { create(:account) }
  let(:organization) { create(:organization) }
  let!(:membership) { create(:membership, account: account, organization: organization, role: :owner) }
  let!(:puck) { Coworkers::Puck.create!(account: account, organization: organization, name: "Ops", instructions: "Help") }

  before do
    allow(Coworkers).to receive(:enabled?).and_return(true)
    allow(Coworkers::ExecuteJob).to receive(:perform_later)
    allow(NetworkGuard).to receive(:safe_url?).and_return(true)
    allow(NetworkGuard).to receive(:private_target?).and_return(false)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  it "connects GitHub and an MCP app, and adds a site, from the rules panel" do
    get member_coworker_path(puck, panel: "rules")
    expect(response.body).to include("coworkers-apps", "coworkers-add-github", "coworkers-site-form")
    post member_coworker_connections_path(puck, connection: { provider: "github", access: "read" })
    allow(Coworkers::Mcp).to receive(:list_tools).and_return([ { "name" => "search", "description" => "", "input_schema" => {}, "read_only" => true } ])
    post member_coworker_connections_path(puck), params: { connection: { provider: "mcp", name: "Notion", url: "https://mcp.example.com/mcp", token: "t", access: "write" } }
    expect(puck.connections.pluck(:provider, :name)).to contain_exactly([ "github", "GitHub" ], [ "mcp", "Notion" ])
    expect(puck.connections.find_by(provider: "mcp").tools.sole["name"]).to eq("search")
    post member_coworker_sites_path(puck), params: { site: { domain: "app.example.com", username: "jane", password: "s3cret" } }
    get member_coworker_path(puck, panel: "rules")
    expect(response.body).to include("app.example.com")
    expect(response.body).not_to include("s3cret")
  end

  it "keeps the connection card with an error when the app cannot be reached (CYRA-1126)" do
    allow(NetworkGuard).to receive(:resolved_public_address).and_return("93.184.215.14")
    stub_request(:post, "https://mcp.example.com/mcp").to_raise(Errno::ECONNREFUSED)
    post member_coworker_connections_path(puck), params: { connection: { provider: "mcp", name: "Notion", url: "https://mcp.example.com/mcp", token: "t", access: "read" } }
    expect(response).to redirect_to(member_coworker_path(puck, panel: "rules"))
    connection = puck.connections.find_by!(provider: "mcp")
    expect(connection.last_error).to eq("unreachable")

    stub_request(:post, "https://mcp.example.com/mcp").to_timeout
    patch member_coworker_connection_path(puck, connection)
    expect(response).to redirect_to(member_coworker_path(puck, panel: "rules"))
    expect(connection.reload.last_error).to eq("timeout")
    get member_coworker_path(puck, panel: "rules")
    expect(response.body).to include("Notion").and match(/Non risponde|Not answering/)
  end

  it "shows the last screen of a past task without a way to drive it (CYRA-1510)" do
    run = personal_task(puck, status: "completed", runtime_state: { "screen_url" => "https://app.example.com/reports" })
    run.screen.attach(io: StringIO.new("\xFF\xD8\xFFfake".b), filename: "screen.jpg", content_type: "image/jpeg")
    get member_coworker_path(puck, panel: "tasks")
    screen = Nokogiri::HTML(response.body).at_css('[data-test="coworkers-screen"]')
    expect(screen.text).to include("app.example.com/reports")
    expect(screen.css("form, button")).to be_empty
  end

  it "shows the connected computer and disconnects it in one click" do
    device, = Coworkers::Device.issue(account: account, organization: organization, name: "Laptop")
    device.update!(last_seen_at: Time.current)
    get member_coworker_path(puck, panel: "rules")
    expect(response.body).to include("Laptop", 'data-online="true"')
    delete member_coworker_device_path(puck, device)
    expect(device.reload.revoked_at).to be_present
  end
end
