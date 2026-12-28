# frozen_string_literal: true

require "spec_helper"
require "fileutils"
require "open3"
require "tmpdir"

# The test runners keep their advisory list between runs, and the audit alone never refreshes an existing one: a gem
# whose fix was already published kept blocking the release of 0.296.2.
RSpec.describe "bin/bundler-audit" do
  def git(*args, dir:)
    output, status = Open3.capture2e("git", "-c", "user.name=Test", "-c", "user.email=test@example.test",
                                     "-c", "commit.gpgsign=false", *args, chdir: dir)
    raise output unless status.success?

    output.strip
  end

  def audit(database)
    root = File.expand_path("../..", __dir__)
    Open3.capture2e({ "BUNDLER_AUDIT_DB" => database }, File.join(root, "bin/bundler-audit"), chdir: root)
  end

  around do |example|
    Dir.mktmpdir do |dir|
      @origin = File.join(dir, "origin")
      @database = File.join(dir, "database")
      FileUtils.mkdir_p(File.join(@origin, "gems"))
      File.write(File.join(@origin, "gems", ".keep"), "")
      git("init", "-q", "-b", "master", dir: @origin)
      git("add", ".", dir: @origin)
      git("commit", "-q", "-m", "First list", dir: @origin)
      git("clone", "-q", @origin, @database, dir: dir)
      example.run
    end
  end

  it "refreshes an existing advisory list before the check" do
    git("commit", "-q", "--allow-empty", "-m", "Newer list", dir: @origin)

    output, status = audit(@database)

    expect(status).to be_success, output
    expect(git("rev-parse", "HEAD", dir: @database)).to eq(git("rev-parse", "HEAD", dir: @origin))
  end

  it "still checks with the list it has when the refresh fails" do
    FileUtils.rm_r(@origin)

    output, status = audit(@database)

    expect(status).to be_success, output
    expect(output).to include("No vulnerabilities found")
  end
end
