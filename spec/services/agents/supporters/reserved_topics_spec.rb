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

  # CYRA-1221 — a person decides on money, personal data, deleting data, access and secrets.
  it "does not let a named addition clear an unrelated ambiguous migration" do
    paths = %w[db/migrate/20261204000000_add_rank.rb db/migrate/20261204000001_rewrite_accounts.rb]

    expect(topics.classify(text: "Add a rank column", paths:).tier).to eq(described_class::PERSON)
  end

  it "reserves money, personal data, security and deleting data" do
    expect(topics.match(text: "Change the invoice totals").map(&:topic)).to include("money")
    expect(topics.match(text: "Export the personal data of a customer").map(&:topic)).to include("personal_data")
    expect(topics.match(text: "Rotate the webhook secret").map(&:topic)).to include("security")
    expect(topics.match(text: "Purge the old rows").map(&:topic)).to include("data_deletion")
  end

  it "does not reserve what customers see" do
    expect(topics.match(text: "Fix the customer-facing error message")).to be_empty
  end

  # AC-3 — an ambiguous word is not a topic: what the plan does decides.
  it "does not reserve the word token by itself" do
    expect(topics.match(text: "Rename the CSS design token for the header")).to be_empty
    expect(topics.classify(text: "Tokenize the search query and count each token").tier).to be_nil
  end

  # CYRA-1445 — a plan that names who may see a page does not change who may see it.
  it "does not reserve a plan that only names permissions, and still reports the words" do
    plan = "Mostra il riepilogo solo a chi ha i permessi. It reuses the authorization check and the permission list."

    expect(topics.match(text: plan)).to be_empty
    expect(topics.classify(text: plan).tier).to be_nil
    expect(topics.mentions(plan)).to contain_exactly("permission", "permessi", "authorization")
  end

  it "keeps a declared security change and the access files for a person" do
    declared = described_class::Entry.new(value: "security", source: :supporter, topic: "security", tier: described_class::PERSON)

    expect(topics.classify(text: "Let members export", declarations: [ declared ]).tier).to eq(described_class::PERSON)
    expect(topics.classify(text: "Check the permissions", paths: %w[app/services/auth/login.rb]).tier).to eq(described_class::PERSON)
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

  # CYRA-1221 — two lists: always a person, or approvable with extra proof.
  describe "the two lists" do
    # AC-5
    it "keeps every built-in topic in exactly one list" do
      words = described_class::BUILT_IN.values.flatten
      expect(words).to eq(words.uniq)
      expect(topics.entries.select { |entry| entry.source == :built_in }.map(&:tier).uniq).to eq([ described_class::PERSON ])

      { "app/controllers/auth/sessions_controller.rb" => described_class::PERSON,
        "config/credentials.yml.enc" => described_class::PERSON,
        ".kamal/secrets" => described_class::PERSON,
        ".github/workflows/ci.yml" => described_class::GUARDED,
        ".kamal/hooks/pre-deploy" => described_class::GUARDED,
        "config/deploy.yml" => described_class::GUARDED,
        "Dockerfile" => described_class::GUARDED,
        "db/migrate/20261104000000_add_rank_to_items.rb" => described_class::GUARDED }.each do |path, tier|
        tiers = topics.classify(text: "Tidy up", paths: [ path ])
        expect([ tiers.tier, (tiers.person + tiers.guarded).size ]).to eq([ tier, 1 ]), path
      end
    end

    it "reads a data change that only adds as the second list" do
      tiers = topics.classify(text: "Add a new column rank to items.", paths: %w[db/migrate/20261104000000_rank.rb db/schema.rb])

      expect(tiers.tier).to eq(described_class::GUARDED)
      expect(tiers.guarded.map(&:topic).uniq).to eq([ "data_addition" ])
    end

    # AC-4
    it "reads a plan that removes a column or deletes data as the first list" do
      expect(topics.classify(text: "Togliere la colonna legacy_code dagli ordini.").tier).to eq(described_class::PERSON)
      expect(topics.classify(text: "Drop the old table of sessions.").tier).to eq(described_class::PERSON)
      expect(topics.classify(text: "Cancellare i dati dei clienti inattivi.").tier).to eq(described_class::PERSON)
      expect(topics.classify(text: "Tidy up", paths: %w[db/migrate/20261104000000_remove_legacy_code.rb]).tier)
        .to eq(described_class::PERSON)
    end

    # R-1 — a database change that says neither what it adds nor what it removes is not trusted to be an addition.
    it "reads a data change it cannot tell apart as the first list" do
      tiers = topics.classify(text: "Rework the orders.", paths: %w[db/migrate/20261104000000_orders.rb])

      expect(tiers.tier).to eq(described_class::PERSON)
      expect(tiers.person.map(&:topic)).to eq([ "data_unclear" ])
    end

    # The schema file changes only through a migration: a plan that cites it alone is reading it.
    it "does not reserve a plan that only cites the schema file" do
      expect(topics.classify(text: "Sum the hours of each phase by year.", paths: %w[db/schema.rb]).tier).to be_nil
      expect(topics.classify(text: "Drop the old table of sessions.", paths: %w[db/schema.rb]).tier).to eq(described_class::PERSON)
      expect(topics.classify(text: "Rework the orders.", paths: %w[db/migrate/20261104000000_orders.rb db/schema.rb]).tier)
        .to eq(described_class::PERSON)
    end

    it "keeps the first list when a plan adds a column and drops another" do
      tiers = topics.classify(text: "Add a column rank and remove the column position.",
                              paths: %w[db/migrate/20261104000000_add_rank.rb])

      expect(tiers.tier).to eq(described_class::PERSON)
    end

    it "adds the organization's and the project's second lists" do
      create(:agent_automator_setting, organization:, supporter_guarded_topics: "analytics")
      project.update!(supporter_guarded_topics: "app/services/exports/")

      expect(topics.classify(text: "Count the analytics events").tier).to eq(described_class::GUARDED)
      expect(topics.classify(text: "Tidy up", paths: %w[app/services/exports/csv.rb]).tier).to eq(described_class::GUARDED)
      expect(topics.match(text: "Count the analytics events")).to be_empty
    end

    # AC-6
    it "lets a project add to both lists without removing a built-in topic of the first" do
      built_in = topics.entries.select { |entry| entry.source == :built_in }.map(&:value)
      project.update!(supporter_reserved_topics: "mailchimp", supporter_guarded_topics: "analytics")

      fresh = described_class.new(organization:, project:)
      expect(fresh.entries.select(&:person?).map(&:value)).to include(*built_in, "mailchimp")
      expect(fresh.entries.reject(&:person?).map(&:value)).to eq([ "analytics" ])
    end

    # AC-9
    it "keeps a built-in topic on the first list when a project writes it on the second" do
      project.update!(supporter_guarded_topics: "pagamento\npayment")

      tiers = topics.classify(text: "Riprovare il pagamento fallito")
      expect(tiers.tier).to eq(described_class::PERSON)
      expect(tiers.guarded).to be_empty
    end

    it "counts an entry on both lists of a project as the first" do
      project.update!(supporter_reserved_topics: "mailchimp", supporter_guarded_topics: "mailchimp")

      expect(topics.classify(text: "Switch the Mailchimp list").tier).to eq(described_class::PERSON)
    end
  end
end
