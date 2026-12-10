require "rails_helper"

RSpec.describe Coworkers::SlackProjectMatch do
  let(:organization) { create(:organization) }
  let(:rails_project) { create(:project, organization: organization, key: "CYRA", name: "Rails app") }
  let(:shop) { create(:project, organization: organization, key: "SHOP", name: "Storefront") }
  let(:projects) { [ rails_project, shop ] }

  before { create(:github_repository, project: rails_project, full_name: "bussolabs/closeyourit-rails") }

  def match(text) = described_class.call(projects: projects, text: text)

  it "prefers a repository link over keys and names" do
    expect(match("SHOP broke, see <https://github.com/BussoLabs/closeyourit-rails.git|repo>.")).to eq([ rails_project ])
    expect(match("see github.com/bussolabs/closeyourit-rails.")).to eq([ rails_project ])
  end

  it "matches a key only as written and a name as a whole word" do
    expect(match("CYRA-12 is back")).to eq([ rails_project ])
    expect(match("the storefront is slow")).to eq([ shop ])
    expect(match("shop and cyra are words here, storefronts too")).to eq([])
  end

  it "returns every project the conversation names" do
    expect(match("CYRA and SHOP are both down")).to eq([ rails_project, shop ])
  end

  it "recognizes repositories with dots inside their name" do
    create(:github_repository, project: shop, full_name: "acme/shop.example.com")
    expect(match("see https://github.com/acme/shop.example.com/pull/3")).to eq([ shop ])
    expect(match("clone https://github.com/acme/shop.example.com.git today")).to eq([ shop ])
    expect(match("see github.com/acme/shop.example.com.")).to eq([ shop ])
    expect(match("https://github.com/acme/shop.example")).to eq([])
  end

  it "ignores links to repositories of other projects" do
    expect(match("https://github.com/someone/else")).to eq([])
  end
end
