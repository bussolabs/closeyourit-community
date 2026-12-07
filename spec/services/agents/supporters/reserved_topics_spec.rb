# frozen_string_literal: true

require "rails_helper"

# CYAU-235 — built-in topics, plus the ones the organization and the project add. Adding only: a project
# never removes what the organization or the built-in list reserve.
RSpec.describe Agents::Supporters::ReservedTopics do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization: organization) }

  def topics = described_class.new(organization: organization, project: project)

  it "reserves the built-in topics on every project" do
    expect(topics.match(text: "Should the price include VAT?")).to be_present
    expect(topics.match(text: "Rename the helper to formatLabel")).to be_empty
  end

  # CYRA-1326 — a person decides on money, secrets and deleting data, and on nothing else built in.
  it "reserves money, security and deleting data" do
    expect(topics.match(text: "Change the invoice totals").map(&:topic)).to include("money")
    expect(topics.match(text: "Rotate the webhook token").map(&:topic)).to include("security")
    expect(topics.match(text: "Purge the old rows").map(&:topic)).to include("data_deletion")
  end

  it "no longer reserves personal data or what customers see" do
    expect(topics.match(text: "Reword the privacy page and the GDPR notice")).to be_empty
    expect(topics.match(text: "Fix the customer-facing error message")).to be_empty
  end

  it "matches words whole, in any case" do
    create(:agent_automator_setting, organization: organization, supporter_reserved_topics: "stripe")
    expect(topics.match(text: "Retry the STRIPE webhook")).to be_present
    expect(topics.match(text: "stripes on the chart")).to be_empty
  end

  it "adds the organization topics and the project topics together" do
    create(:agent_automator_setting, organization: organization, supporter_reserved_topics: "stripe\n")
    project.update!(supporter_reserved_topics: "  paypal  \n\nmailchimp")

    sources = topics.entries.map { |entry| [ entry.value, entry.source ] }
    expect(sources).to include([ "stripe", :organization ], [ "paypal", :project ], [ "mailchimp", :project ])
    expect(topics.match(text: "Switch the PayPal sandbox")).to be_present
  end

  it "treats a line with a slash as a code path, matched by prefix" do
    project.update!(supporter_reserved_topics: "app/services/billing/")
    expect(topics.match(text: "Tidy up", paths: [ "app/services/billing/invoice.rb" ])).to be_present
    expect(topics.match(text: "Tidy up", paths: [ "app/services/reports/total.rb" ])).to be_empty
  end

  # CYRA-1333 — the files of secrets and money are reserved on every project, whatever the text says.
  describe "the built-in files" do
    def touched(*paths) = topics.match(text: "Tidy up", paths: paths)

    it "reserves the files of secrets and credentials" do
      [ "app/models/secrets/variable.rb", "app/services/secrets/variables/set.rb", "config/credentials/production.yml.enc",
        "config/master.key", ".env.production", "app/models/agents/claude_credential.rb",
        "app/models/integrations/credential.rb" ].each do |path|
        expect(touched(path).map { |entry| [ entry.value, entry.topic, entry.source ] })
          .to eq([ [ path, "security", :built_in ] ]), path
      end
    end

    it "reserves the files of payments, prices, invoices and subscriptions" do
      [ "app/services/payments/charge.rb", "app/models/billing/plan.rb", "app/services/pricing/quote.rb",
        "app/models/invoice.rb", "app/views/pages/prices.html.erb", "app/models/subscriptions/renewal.rb" ].each do |path|
        expect(touched(path).map(&:topic)).to eq([ "money" ]), path
      end
    end

    it "does not reserve a file outside the list, even when its name sounds alike" do
      [ "app/models/ticketing/subscription.rb", "app/views/items/index.html.erb", "app/javascript/controllers/token_field_controller.js",
        "app/services/agents/supporters/reserved_topics.rb", ".kamal/secrets-common", "app/models/pricelist_note.rb" ].each do |path|
        expect(touched(path)).to be_empty, path
      end
    end

    it "names each touched file once" do
      expect(touched("app/models/secrets/variable.rb", "./app/models/secrets/variable.rb").map(&:value))
        .to eq([ "app/models/secrets/variable.rb" ])
    end

    it "stays out of the entries, so the delivery check still reads only the paths a person listed" do
      expect(topics.entries.select(&:path?)).to be_empty
    end
  end

  it "says which entry matched and where it comes from" do
    project.update!(supporter_reserved_topics: "paypal")
    entry = topics.match(text: "PayPal refund flow").find { |match| match.value == "paypal" }
    expect(entry.source).to eq(:project)
  end
end
