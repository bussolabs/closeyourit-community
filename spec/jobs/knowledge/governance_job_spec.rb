# frozen_string_literal: true

require "rails_helper"

RSpec.describe Knowledge::GovernanceJob, type: :job do
  let(:project) { create(:project) }
  let(:page) { create(:knowledge_page, project:, status: :in_review, body: "README.md must include `mise`") }

  it "queues a check on approval and edits, clears stale results and ignores rejected pages" do
    expect { page }.not_to have_enqueued_job(described_class)
    expect { page.update!(status: :published) }.to have_enqueued_job(described_class).with(page_id: page.id)
    described_class.perform_now(page_id: page.id)
    expect(page.reload.governance.fetch("results")).to eq(project.id => [])
    expect { page.update!(body: "README.md must include `setup`") }.to have_enqueued_job(described_class)
    expect(page.governance).to be_empty
    page.update!(status: :rejected)
    described_class.perform_now(page_id: page.id)
    expect(page.reload.governance).to be_empty
  end

  it "keeps only evidence-bound model readings for permitted paths" do
    text = "The README.md installation section needs a mise reference."
    item = { "file" => "README.md", "value" => "mise", "key" => false, "negative" => false, "evidence" => text }
    expect(Knowledge::InterpretPolicy.validated(item, text).check("mise")).to eq("pass")
    [ { "file" => "../README.md" }, { "value" => "invented" }, { "key" => true }, { "negative" => "false" },
      { "evidence" => "A different instruction" } ].each do |change|
      expect(Knowledge::InterpretPolicy.validated(item.merge(change), text)).to be_nil
    end
  end

  it "checks required text and prohibited keys using presence, not truthiness" do
    required, forbidden = Knowledge::RepositoryPolicy.extract("README.md must contain `setup`\nNever add packageManager to package.json")
    expect(Knowledge::RepositoryPolicy.extract("README.md must include setup.")).to eq([ required ])
    expect(required.check(nil)).to eq("fail")
    expect(required.check("setup")).to eq("pass")
    expect(forbidden.check('{"packageManager":false}')).to eq("fail")
    expect(forbidden.check('{"description":"packageManager"}')).to eq("pass")
    expect(forbidden.check("{")).to eq("unknown")
    expect(forbidden.check(nil)).to eq("pass")
    expect(Knowledge::RepositoryPolicy.extract("If applicable, README.md must include `setup`")).to be_empty
    expect(Knowledge::RepositoryPolicy.extract("Never use `secret` in ../README.md")).to be_empty
  end
end
