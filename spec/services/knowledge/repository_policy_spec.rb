# frozen_string_literal: true

require "rails_helper"

RSpec.describe Knowledge::RepositoryPolicy do
  let(:repository) { instance_double(Github::Repository, github_installation_id: 1, full_name: "demo/shop", default_branch: "main") }
  let(:client) { instance_double(Github::Client) }
  let(:rules) { described_class.extract("README.md must include `setup`\nNever add `packageManager` to package.json") }
  let(:truncated) { false }

  before { allow(Github::Client).to receive(:new).and_return(client) }

  def file(path, mode: "100644", size: 10) = { "path" => path, "mode" => mode, "size" => size, "sha" => path }

  def tree(*entries) = allow(client).to receive(:git_tree).and_return({ entries:, truncated: })

  def results = described_class.new(repository).evaluate(rules)

  it "reads the listed files and reports each rule" do
    tree(file("README.md"), file("package.json"))
    allow(client).to receive(:blob).with(1, "demo/shop", "README.md").and_return(+"Run setup")
    allow(client).to receive(:blob).with(1, "demo/shop", "package.json").and_return(+'{"packageManager":"x"}')
    expect(results).to eq(%w[pass fail])
  end

  it "judges a missing file only when the whole list was read" do
    tree
    expect(results).to eq(%w[fail pass])
    allow(client).to receive(:git_tree).and_return({ entries: [], truncated: true })
    expect(results).to eq(%w[unknown unknown])
  end

  it "does not follow links or read files that are too large, missing or not text" do
    tree(file("README.md", mode: "120000"), file("package.json", size: 1.megabyte))
    expect(results).to eq(%w[unknown unknown])
    tree(file("README.md"), file("package.json"))
    allow(client).to receive(:blob).and_return(nil, "\xFF".b)
    expect(results).to eq(%w[unknown unknown])
  end

  it "reports nothing without a repository, a list or a working connection" do
    expect(described_class.new(nil).evaluate(rules)).to be_empty
    allow(client).to receive(:git_tree).and_return(nil)
    expect(results).to be_empty
    allow(client).to receive(:git_tree).and_raise(Github::Client::Error.new("offline", code: "X"))
    expect(results).to be_empty
  end

  it "ignores lines without an obligation and JSON that is not an object" do
    expect(described_class.extract("README.md mentions `setup`")).to be_empty
    expect(described_class.extract("package.json never uses packageManager").map(&:value)).to eq([ "packageManager" ])
    expect(rules.last.check("[]")).to eq("unknown")
  end

  describe Knowledge::InterpretPolicy do
    let(:text) { "The README.md installation section needs a mise reference." }
    let(:item) { { "file" => "README.md", "value" => "mise", "key" => false, "negative" => false, "evidence" => text } }

    before do
      allow(Ai::Feature).to receive(:enabled?).and_return(true)
      allow(Ai::Llm::Client).to receive(:new)
    end

    it "adds only valid model readings to the local ones" do
      allow(Ai::Structured).to receive(:call).and_return({ "rules" => [ item, "text", item.merge("value" => nil) ] })
      expect(described_class.call(text).map(&:value)).to eq([ "mise" ])
    end

    it "keeps the local readings when the model fails or answers badly" do
      local = "package.json must include `name`\n"
      allow(Ai::Structured).to receive(:call).and_return({ "rules" => "none" })
      expect(described_class.call(local + text).map(&:value)).to eq([ "name" ])
      allow(Ai::Structured).to receive(:call).and_raise(KeyError)
      expect(described_class.call(local + text).map(&:value)).to eq([ "name" ])
    end

    it "refuses readings from conditional sentences" do
      quote = "If needed, README.md lists mise."
      expect(described_class.validated(item.merge("evidence" => quote), quote)).to be_nil
    end
  end
end
