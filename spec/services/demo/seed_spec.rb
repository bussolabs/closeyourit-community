# frozen_string_literal: true

require "rails_helper"

# CYRA-1079 — the public demo's sample data: English, and no account whose password is in the code.
RSpec.describe Demo::Seed, type: :service do
  around { |example| with_demo_settings { example.run } }

  let(:organization) { Organizations::Organization.find_by!(slug: App::PublicDemo::ORGANIZATION_SLUG) }
  let(:visitor) { Accounts::Account.find_by!(email: "visitor@example.com") }

  it "requires a dedicated demo before creating any records" do
    with_demo_settings("CLOSEYOURIT_PUBLIC_DEMO" => "false") do
      expect { described_class.call }.to raise_error(described_class::NotConfigured)
      expect(Organizations::Organization.count).to eq(0)
    end
  end

  it "does not repurpose an existing account" do
    existing = create(:account, email: App::PublicDemo.visitor_email)
    expect { described_class.call }.to raise_error(described_class::NotConfigured)
    expect(existing.reload.memberships).to be_empty
  end

  it "requires an isolated installation" do
    create(:organization)
    expect { described_class.call }.to raise_error(described_class::NotConfigured)
    expect(Organizations::Organization.count).to eq(1)
  end

  it "creates English projects, tickets, errors, ideas and pages in the demo organization" do
    described_class.call

    expect(organization.name).to eq("Example Company")
    expect(organization.projects.pluck(:name)).to contain_exactly("Storefront", "Payments API", "Mobile App")
    expect(organization.tickets.pluck(:title)).to match_array(described_class::TICKETS.map(&:second))
    expect(organization.error_groups.count).to eq(described_class::ERRORS.size)
    expect(Errors::Event.where(project: organization.projects).count).to eq(described_class::ERRORS.sum(&:last))
    expect(Ideas::Idea.where(project: organization.projects).count).to eq(described_class::IDEAS.size)
    expect(organization.knowledge_pages.count).to eq(described_class::PAGES.size)

    texts = organization.tickets.pluck(:title) + Ticketing::Scenario.pluck(:step_given, :step_expected).flatten +
            organization.knowledge_pages.pluck(:body) + organization.projects.pluck(:description)
    expect(texts.join(" ")).not_to match(/\b(il|della|non funziona|quando|progetto)\b/i)
  end

  it "creates one account only, the visitors', with the configured password and no development persona" do
    expect { described_class.call }.to change(Accounts::Account, :count).from(0).to(1)

    expect(visitor).not_to be_god
    expect(visitor).to be_shared_demo
    expect(visitor.locale).to eq("en")
    expect(visitor.authenticate("Look-only-1")).to eq(visitor)
    expect(visitor.authenticate("Password123!")).to be(false)
    expect(Accounts::Account.where(email: Dev::Personas.all.pluck(:email))).to be_empty
    expect(organization.memberships.pluck(:account_id)).to eq([ visitor.id ])
    expect(organization.memberships.sole).to be_member
    resolver = Authorization::Resolver.new(account: visitor, organization:)
    expect(resolver.can?("permissions.manage")).to be(false)
    expect(resolver.can?("tickets.edit", scope: organization.projects.first)).to be(false)
    expect(Authorization::VisibleScope.new(account: visitor, organization:).projects.count).to eq(3)
  end

  it "creates nothing that sends a message or calls an address" do
    described_class.call

    expect(Uptime::Monitor.count).to eq(0)
    expect(organization.alerting_rules.count).to eq(0)
    expect(organization.alerting_channels.count).to eq(0)
    expect(organization.integration_credentials.count).to eq(0)
    expect(organization.api_tokens.count).to eq(0)
  end

  it "adds nothing when the demo organization is already there" do
    described_class.call

    expect { described_class.call }.not_to(change { [ Accounts::Account.count, Ticketing::Ticket.count ] })
  end

  it "refuses to run without the visitors' email or password, and creates nothing" do
    with_demo_settings("DEMO_ACCOUNT_PASSWORD" => nil) do
      expect { described_class.call }.to raise_error(described_class::NotConfigured)
    end
    with_demo_settings("DEMO_ACCOUNT_EMAIL" => "") do
      expect { described_class.call }.to raise_error(described_class::NotConfigured)
    end
    expect(Organizations::Organization.count).to eq(0)
  end

  it "refuses to turn an administrator into the visitors' account" do
    create(:account, email: "visitor@example.com", god: true)

    expect { described_class.call }.to raise_error(described_class::NotConfigured)
    expect(Organizations::Organization.count).to eq(0)
  end
end
