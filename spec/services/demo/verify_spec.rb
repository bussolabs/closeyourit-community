# frozen_string_literal: true

require "rails_helper"

RSpec.describe Demo::Verify do
  around { |example| with_demo_settings { example.run } }
  before { Demo::Seed.call }

  it "accepts the isolated English examples" do
    expect(described_class.call).to be(true)
  end

  it "refuses a normal installation" do
    with_demo_settings("CLOSEYOURIT_PUBLIC_DEMO" => "false") do
      expect { described_class.call }.to raise_error("Demo not explicitly enabled")
    end
  end

  it "refuses unrelated accounts" do
    create(:account)
    expect { described_class.call }.to raise_error("Unexpected accounts")
  end

  it "refuses changed examples" do
    Ticketing::Ticket.first.update!(title: "Changed")
    expect { described_class.call }.to raise_error("Unexpected tickets")
  end

  it "refuses public administrator credentials" do
    create(:account, god: true, password: "Look-only-1")
    expect { described_class.call }.to raise_error("Public administrator password")
  end

  it "rejects an elevated visitor" do
    Accounts::Account.find_by!(email: App::PublicDemo.visitor_email).update!(god: true)
    expect { described_class.call }.to raise_error("Unsafe visitor credentials")
  end

  it "rejects a second tenant" do
    create(:organization)
    expect { described_class.call }.to raise_error("Unexpected organizations")
  end

  it "refuses an administrative membership" do
    Connections::Membership.sole.update!(role: :admin)
    expect { described_class.call }.to raise_error("Unsafe membership")
  end

  it "rejects unexpected project names" do
    Organizations::Organization.sole.projects.first.update!(name: "Unrelated project")
    expect { described_class.call }.to raise_error("Unexpected projects")
  end

  it "rejects unrelated knowledge entries" do
    Organizations::Organization.sole.knowledge_pages.first.update!(title: "Unexpected page")
    expect { described_class.call }.to raise_error("Unexpected pages")
  end

  it "rejects an active notification rule" do
    create(:alerting_rule, organization: Organizations::Organization.sole)
    expect { described_class.call }.to raise_error("External integration, token or upload present")
  end
end
