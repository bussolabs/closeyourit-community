require "rails_helper"
require "timeout"

RSpec.describe "External proposal concurrency", type: :request do
  self.use_transactional_tests = false

  before do
    allow(Coworkers).to receive(:enabled?).and_return(true)
    allow(NetworkGuard).to receive_messages(safe_url?: true, private_target?: false)
    @organization = create(:organization)
    @account = create(:account)
    create(:membership, account: @account, organization: @organization, role: :owner)
    @puck = Coworkers::Puck.create!(account: @account, organization: @organization, name: "App", instructions: "Help")
    @run = @puck.runs.create!(kind: "chat", input: "Go", account: @account, status: "completed")
    @connection = @puck.connections.create!(provider: "mcp", name: "App", url: "https://example.com/mcp", access: "write")
    @proposal = @run.action_proposals.create!(organization: @organization, account: @account, kind: :external_tool,
                                             payload: { "connection_id" => @connection.id, "tool" => "write" })
    post login_path, params: { email: @account.email, password: "Secret123!" }
  end

  after do
    # Fixture cleanup deliberately repeats attachment and association lookups.
    allow_n_plus_one do
      @puck&.runs&.reload&.each(&:destroy!)
      @puck&.reload&.destroy!
      @organization&.destroy!
      @account&.destroy!
    end
  end

  it "commits its claim, rejects concurrent confirm and discard and serves a page before the app answers" do
    entered = Queue.new
    release = Queue.new
    allow(Coworkers::Mcp).to receive(:call_tool) do
      entered << ActiveRecord::Base.connection.transaction_open?
      release.pop
      { error: false, text: "Done" }
    end
    first = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        Assistant::Proposals::Confirm.call(proposal: Assistant::Proposal.find(@proposal.id),
                                           account: @account, organization: @organization)
      end
    end
    expect(Timeout.timeout(10) { entered.pop }).to be(false)
    Timeout.timeout(10) do
      expect(@proposal.discard_safely!).to be(false)
      # Repeated request authentication is expected; this is a concurrency probe, not an N+1 probe.
      allow_n_plus_one do
        post confirm_member_coworker_proposal_path(@puck, @proposal)
        expect(response).to have_http_status(:see_other)
        expect(flash[:alert]).to be_present
        get member_coworker_path(@puck)
      end
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('data-status="running"')
      @proposal.with_lock { expect(@proposal).to be_status_running }
    end
    release << true
    expect(Timeout.timeout(10) { first.value }).to be_ok
    expect(@proposal.reload).to be_status_confirmed
    expect(Coworkers::Mcp).to have_received(:call_tool).once
  ensure
    release << true
    first&.join(10)
    first&.kill if first&.alive?
  end
end
