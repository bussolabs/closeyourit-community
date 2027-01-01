# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Cli::V1::Tickets::Leases", type: :request do
  let(:account) { create(:account) }
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:, key: "CYRA") }
  let(:ticket) { create(:ticket, project:, organization:) }
  let(:database_now) { Time.zone.parse("2026-08-06 09:00:00") }
  let(:secret) { Accounts::ApiTokens::Issue.call(account:, organization:, name: "CLI").value[:secret] }
  let(:headers) { { "Authorization" => "Bearer #{secret}" } }
  let(:lease_path) { "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}/lease" }
  let(:lease) { Ticketing::Lease.where(ticket:).sole }

  before do
    create(:membership, account:, organization:, role: :owner)
    allow(DatabaseClock).to receive(:current).and_return(database_now)
  end

  # Sees the project without tickets.assign.
  def member_headers
    member = create(:account)
    create(:membership, account: member, organization:, role: :member)
    create(:project_membership, account: member, project:)
    member_secret = Accounts::ApiTokens::Issue.call(account: member, organization:, name: "CLI").value[:secret]
    { "Authorization" => "Bearer #{member_secret}" }
  end

  def error_code = response.parsed_body.dig("error", "code")

  it "refuses a direct claim on a ticket reserved for Puckies" do
    ticket.update!(execution_destination: "puckies", execution_version: 1, execution_proposal_id: SecureRandom.uuid)
    post lease_path, headers:, params: { ttl_seconds: 3600 }

    expect(response).to have_http_status(:conflict)
    expect(error_code).to eq("R409-QUEUE-008")
    expect(Ticketing::Lease.where(ticket:)).to be_empty
  end

  describe "POST lease" do
    # The machines' keys stay, empty: installed scripts read this answer.
    it "takes the ticket and answers 201 with the whole lease" do
      post lease_path, headers:, params: { run_id: "script-1", ttl_seconds: 3600 }

      expect(response).to have_http_status(:created)
      expect(response.parsed_body["data"]).to eq(
        "run_id" => "script-1", "agent" => nil, "execution_phase" => nil, "profile_digest" => nil,
        "expires_at" => (database_now + 1.hour).iso8601(3), "review_depth" => nil, "release" => nil,
        "command" => "continue", "ticket" => ticket.code, "host_id" => nil, "account_id" => account.id,
        "held_by" => { "kind" => "account", "id" => account.id, "name" => account.name }
      )
    end

    it "lasts eight hours when no time is asked" do
      post lease_path, headers: headers

      expect(response).to have_http_status(:created)
      expect(lease.expires_at).to eq(database_now + 8.hours)
    end

    it "answers 200 to the same token, without moving the end" do
      post lease_path, headers:, params: { ttl_seconds: 3600 }
      post lease_path, headers:, params: { ttl_seconds: 7200 }

      expect(response).to have_http_status(:ok)
      expect(lease.expires_at).to eq(database_now + 3600.seconds)
    end

    it "lets the same token take the ticket again after a release" do
      post lease_path, headers:, params: { ttl_seconds: 3600 }
      delete lease_path, headers: headers

      post lease_path, headers:, params: { ttl_seconds: 3600 }

      expect(response).to have_http_status(:created)
      expect(lease.account_id).to eq(account.id)
    end

    it "takes the ticket again under a new run once the lease has expired" do
      post lease_path, headers:, params: { ttl_seconds: 3600 }
      first_run = lease.run_id
      lease.update!(expires_at: database_now - 1.second)

      post lease_path, headers:, params: { ttl_seconds: 3600 }

      expect(response).to have_http_status(:created)
      expect(lease.reload.expires_at).to eq(database_now + 3600.seconds)
      expect(lease.run_id).not_to eq(first_run)
    end

    it "answers 409 R409-LEASE-001 with the person who holds the ticket" do
      holder = create(:account, name: "Ann Lee")
      create(:ticket_lease, ticket:, account: holder, expires_at: database_now + 1.hour)

      post lease_path, headers:, params: { ttl_seconds: 3600 }

      expect(response).to have_http_status(:conflict)
      expect(error_code).to eq("R409-LEASE-001")
      expect(response.parsed_body.dig("error", "details", "holder"))
        .to include("expires_at" => (database_now + 1.hour).iso8601(3),
                    "held_by" => { "kind" => "account", "id" => holder.id, "name" => "Ann Lee" })
    end

    it "answers 422 R422-LEASE-001 to a time out of range, without writing" do
      post lease_path, headers:, params: { ttl_seconds: 0 }

      expect(response).to have_http_status(:unprocessable_content)
      expect(error_code).to eq("R422-LEASE-001")
      expect(Ticketing::Lease.count).to eq(0)
    end

    it "answers 404 for a ticket of another organization" do
      other = create(:ticket, organization: create(:organization))
      post "/cli/v1/projects/#{other.project_id}/tickets/#{other.id}/lease", headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "answers 403 to a member who sees the project without tickets.assign" do
      post lease_path, headers: member_headers

      expect(response).to have_http_status(:forbidden)
      expect(error_code).to eq("R403-CLIAUTH-002")
    end

    it "answers 401 without a token" do
      post lease_path

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "PUT lease" do
    it "extends the lease I hold" do
      post lease_path, headers:, params: { ttl_seconds: 600 }
      put lease_path, headers:, params: { ttl_seconds: 3600 }

      expect(response).to have_http_status(:ok)
      expect(lease.expires_at).to eq(database_now + 3600.seconds)
    end

    it "answers 409 for the lease of someone else, and leaves it alone" do
      create(:ticket_lease, ticket:, expires_at: database_now + 1.hour)

      put lease_path, headers:, params: { ttl_seconds: 7200 }

      expect(response).to have_http_status(:conflict)
      expect(error_code).to eq("R409-LEASE-001")
      expect(lease.expires_at).to eq(database_now + 1.hour)
    end

    it "answers 404 R404-LEASE-002 with nothing to extend" do
      put lease_path, headers:, params: { ttl_seconds: 3600 }

      expect(response).to have_http_status(:not_found)
      expect(error_code).to eq("R404-LEASE-002")
    end

    # The client keeps no state: a lease taken elsewhere must not need its run id.
    it "extends a lease taken on the page, without knowing its run" do
      create(:ticket_lease, ticket:, account:, run_id: "web:#{SecureRandom.uuid}", expires_at: database_now + 60.seconds)

      put lease_path, headers:, params: { ttl_seconds: 3600 }

      expect(response).to have_http_status(:ok)
      expect(lease.expires_at).to eq(database_now + 3600.seconds)
    end
  end

  describe "DELETE lease" do
    it "releases the lease I hold and frees the ticket" do
      post lease_path, headers:, params: { ttl_seconds: 3600 }

      delete lease_path, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]).to eq("released" => true)
      expect(Ticketing::Lease.where(ticket:)).not_to exist
    end

    it "answers 409 for the lease of someone else, and leaves it alone" do
      create(:ticket_lease, ticket:, expires_at: database_now + 1.hour)

      delete lease_path, headers: headers

      expect(response).to have_http_status(:conflict)
      expect(Ticketing::Lease.where(ticket:)).to exist
    end

    it "answers 401 without a token" do
      delete lease_path

      expect(response).to have_http_status(:unauthorized)
    end
  end
end
