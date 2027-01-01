# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Member::Tickets::Leases", type: :request do
  let(:org) { create(:organization) }
  let(:manager) { create(:account) }
  let(:member) { create(:account) }
  let(:stranger) { create(:account) }
  let(:other_org) { create(:organization) }
  let(:project) { create(:project, organization: org) }
  let(:ticket) { create(:ticket, organization: org, project:) }
  let(:database_now) { Time.zone.parse("2026-08-06 09:00:00") }

  before do
    create(:membership, account: manager, organization: org, role: :owner)
    create(:membership, account: member, organization: org, role: :member)
    create(:membership, account: stranger, organization: other_org, role: :member)
    create(:project_membership, account: member, project:)
    allow(DatabaseClock).to receive(:current).and_return(database_now)
  end

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def held_by_another(**attributes)
    create(:ticket_lease, ticket:, account: create(:account, name: "Ann Lee"), expires_at: database_now + 2.hours, **attributes)
  end

  it "refuses a direct claim on a ticket reserved for Puckies" do
    ticket.update!(execution_destination: "puckies", execution_version: 1, execution_proposal_id: SecureRandom.uuid)
    sign_in(manager)
    post member_ticket_lease_path(ticket)

    expect(flash[:alert]).to be_present
    expect(Ticketing::Lease.where(ticket:)).to be_empty
  end

  describe "POST create" do
    it "sends to the login whoever is not signed in" do
      post member_ticket_lease_path(ticket)

      expect(response).to redirect_to(login_path)
    end

    it "takes the ticket for eight hours" do
      sign_in(manager)

      post member_ticket_lease_path(ticket)

      expect(Ticketing::Lease.where(ticket:).sole)
        .to have_attributes(account_id: manager.id, expires_at: database_now + 8.hours)
    end

    it "lets the same person take the ticket again after a release" do
      sign_in(manager)
      post member_ticket_lease_path(ticket)
      delete member_ticket_lease_path(ticket)

      post member_ticket_lease_path(ticket)

      expect(flash[:alert]).to be_nil
      expect(Ticketing::Lease.where(ticket:).sole.account_id).to eq(manager.id)
    end

    it "takes the ticket again once the lease has expired" do
      sign_in(manager)
      post member_ticket_lease_path(ticket)
      Ticketing::Lease.where(ticket:).update_all(expires_at: database_now - 1.second)

      post member_ticket_lease_path(ticket)

      expect(flash[:alert]).to be_nil
      expect(Ticketing::Lease.where(ticket:).sole.expires_at).to eq(database_now + 8.hours)
    end

    it "says who holds the ticket, and leaves that lease alone" do
      lease = held_by_another
      sign_in(manager)

      post member_ticket_lease_path(ticket)

      expect(flash[:alert]).to include("Ann Lee")
      expect(lease.reload.account.name).to eq("Ann Lee")
    end

    # On the member channel a missing permission goes back home with a notice, not to a 403.
    it "sends back a member without tickets.assign, with no lease" do
      sign_in(member)

      post member_ticket_lease_path(ticket)

      expect(response).to redirect_to(root_path)
      expect(Ticketing::Lease.count).to eq(0)
    end

    it "answers 404 for a ticket of another organization" do
      foreign = create(:ticket, organization: other_org, project: create(:project, organization: other_org))
      sign_in(stranger)

      post member_ticket_lease_path(foreign)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "DELETE destroy" do
    it "frees the ticket for whoever holds it" do
      sign_in(manager)
      post member_ticket_lease_path(ticket)

      delete member_ticket_lease_path(ticket)

      expect(Ticketing::Lease.where(ticket:)).not_to exist
    end

    # The button shows to whoever holds the ticket, even when it was taken from the command line.
    it "releases a lease taken from the command line" do
      create(:ticket_lease, ticket:, account: manager, run_id: "cli:#{SecureRandom.uuid}", expires_at: database_now + 2.hours)
      sign_in(manager)

      delete member_ticket_lease_path(ticket)

      expect(flash[:alert]).to be_nil
      expect(Ticketing::Lease.where(ticket:)).not_to exist
    end

    it "warns about the lease of someone else, and leaves it alone" do
      held_by_another
      sign_in(manager)

      delete member_ticket_lease_path(ticket)

      expect(flash[:alert]).to be_present
      expect(Ticketing::Lease.where(ticket:)).to exist
    end
  end

  describe "on the pages" do
    it "shows the holder's name, and the button that releases the ticket" do
      sign_in(manager)
      post member_ticket_lease_path(ticket)

      get member_ticket_path(ticket)

      expect(response.body).to include("ticket-lease")
      # Compared on the rendered text: an apostrophe in a Faker name is escaped in the source.
      expect(Nokogiri::HTML(response.body).text).to include(manager.name)
      expect(response.body).to include("ticket-lease-release")
      expect(response.body).not_to include("ticket-lease-take")
    end

    it "shows only the notice, and no button, to whoever does not hold the ticket" do
      held_by_another
      sign_in(manager)

      get member_ticket_path(ticket)

      expect(response.body).to include("Ann Lee")
      expect(response.body).not_to include("ticket-lease-take")
      expect(response.body).not_to include("ticket-lease-release")
    end

    it "does not show an expired lease, and offers the ticket again" do
      held_by_another(expires_at: database_now - 1.second)
      sign_in(manager)

      get member_ticket_path(ticket)

      expect(response.body).not_to include("ticket-lease-indicator")
      expect(response.body).to include("ticket-lease-take")
    end

    { list: :list_member_tickets_path, board: :member_tickets_path }.each do |page, path|
      it "shows the holder on the #{page}, never an expired one" do
        create(:ticket_lease, ticket: create(:ticket, organization: org, project:), expires_at: 1.second.ago)
        held_by_another(expires_at: 2.hours.from_now)
        sign_in(manager)

        get public_send(path)

        indicators = Nokogiri::HTML(response.body).css("[data-test^=ticket-lease-indicator]")
        expect(indicators.map { it["data-test"] }.uniq).to eq([ "ticket-lease-indicator-#{ticket.id}" ])
        expect(indicators.first["title"]).to include("Ann Lee")
      end
    end
  end

  # rails-i18n is not mounted: a time format missing in Italian would answer 500 exactly here.
  it "shows the badge on the Italian page" do
    sign_in(manager)
    manager.update!(locale: "it")
    post member_ticket_lease_path(ticket)

    get member_ticket_path(ticket), headers: { "Accept-Language" => "it" }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("In lavorazione da")
  end
end
