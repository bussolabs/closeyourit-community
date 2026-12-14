# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "fileutils"
require "open3"
require "json"
require "yaml"
require "erb"

# Exercise the real entrypoint with a virtual clock and fake commands (CYRA-1410).
RSpec.describe "bin/docker-entrypoint" do
  let(:start) { 1_000_000 }
  let(:root) { File.expand_path("../..", __dir__) }
  let(:script) { File.join(root, "bin/docker-entrypoint") }
  let(:primary_url) { "postgres://app:segreto-primary@db:5432/closeyourit" }
  let(:queue_url) { "postgres://app:segreto-queue@db:5432/closeyourit_queue" }

  let(:web_command) do
    JSON.parse(File.read(File.join(root, "Dockerfile")).lines.grep(/\ACMD /).last.delete_prefix("CMD "))
  end
  let(:worker_command) do
    deploy = YAML.load(ERB.new(File.read(File.join(root, "config/deploy.yml"))).result, aliases: true)
    deploy.dig("servers", "worker", "cmd").split
  end

  around do |example|
    Dir.mktmpdir("docker-entrypoint") do |directory|
      @work = directory
      clock = file("clock")
      File.write(clock, "#{start}\n")
      fake("bin/rails", <<~SH)
        echo "rails $*" >> "#{log}"
        if [ "$1" == "db:prepare" ] && [ -n "$FAKE_PREPARE_FAILS" ]; then echo 'prepare failed' >&2; exit 1; fi
      SH
      fake("bin/thrust", %(echo "started thrust $*" >> "#{log}"))
      fake("fakebin/bundle", <<~SH)
        echo "started bundle $*" >> "#{log}"
        if [ -n "$FAKE_WORKER_FAILS" ]; then echo 'worker failed' >&2; exit 2; fi
      SH
      fake("fakebin/date", <<~SH)
        if [ "$*" != "+%s" ]; then echo "unexpected date format $*" >&2; exit 64; fi
        cat "#{clock}"
      SH
      fake("fakebin/sleep", <<~SH)
        echo "$1" >> "#{file('sleeps')}"
        echo $(( $(cat "#{clock}") + $1 )) > "#{clock}"
      SH
      fake("fakebin/timeout", <<~SH)
        shift 3
        budget="$1"; shift
        echo "$budget" >> "#{file('budgets')}"
        started=$(cat "#{clock}")
        "$@"
        code=$?
        if [ "$code" -eq 99 ]; then echo $(( started + budget )) > "#{clock}"; exit 124; fi
        exit "$code"
      SH
      fake("fakebin/psql", <<~SH)
        url="${@: -1}"
        name=$(basename "$url")
        echo "$name" >> "#{file('attempts')}"
        echo "$PGCONNECT_TIMEOUT" >> "#{file('connect_timeouts')}"
        echo $(( $(cat "#{clock}") + ${FAKE_PSQL_COST:-0} )) > "#{clock}"
        if [ "$FAKE_PSQL_HANGS" == "$name" ]; then exit 99; fi
        now=$(cat "#{clock}")
        if [ "$FAKE_PSQL_READY_AT" -gt 0 ] && [ "$now" -ge "$FAKE_PSQL_READY_AT" ]; then exit 0; fi
        echo "FATAL: connection to $url refused" >&2
        exit 2
      SH
      example.run
    end
  end

  def file(name) = File.join(@work, name)

  def log = file("calls")

  def fake(path, body)
    target = File.join(@work, path)
    FileUtils.mkdir_p(File.dirname(target))
    File.write(target, "#!/bin/bash\n#{body}\n")
    File.chmod(0o755, target)
  end

  def lines(name) = File.exist?(file(name)) ? File.readlines(file(name), chomp: true) : []

  def calls = lines("calls")

  def attempts(name) = lines("attempts").count(name)

  def sleeps = lines("sleeps").map(&:to_i)

  def budgets = lines("budgets").map(&:to_i)

  def connect_timeouts = lines("connect_timeouts").map(&:to_i)

  def elapsed = File.read(file("clock")).to_i - start

  def boot(command, ready_after: 0, env: {})
    environment = {
      "PATH" => "#{File.join(@work, 'fakebin')}:#{ENV.fetch('PATH')}",
      "DATABASE_URL" => primary_url, "QUEUE_DATABASE_URL" => queue_url,
      "FAKE_PSQL_READY_AT" => (start + ready_after).to_s
    }.merge(env)
    Open3.capture2e(environment, script, *command, chdir: @work)
  end

  it "uses the deployed commands and the image's PostgreSQL client" do
    expect(web_command).to eq([ "./bin/thrust", "./bin/rails", "server" ])
    expect(worker_command).to eq(%w[bundle exec rake solid_queue:start])
    expect(File.read(File.join(root, "Dockerfile"))).to match(/apt-get install .*postgresql-client/)
  end

  shared_examples "database wait" do
    [ 0, 40 ].each do |delay|
      it "boots silently when both databases accept connections after #{delay} seconds" do
        output, status = boot(command, ready_after: delay)

        expect(status).to be_success
        expect(output).to be_empty
        expect(elapsed).to eq(delay)
        expect(attempts("closeyourit")).to eq(delay / 2 + 1)
        expect(attempts("closeyourit_queue")).to eq(delay / 2 + 1)
        expect(calls).to eq(expected_calls)
      end
    end

    it "preserves ordinary startup failures after the shared deadline" do
      output, status = boot(command, ready_after: 121, env: failure)

      expect(status).not_to be_success
      expect(elapsed).to eq(120)
      expect(sleeps).to eq([ 2 ] * 60)
      expect(calls).to eq([ expected_calls.first ])
      expect(output.strip).to eq(error)
    end

    it "bounds stalled queue probes by the remaining time" do
      output, status = boot(command, env: { "FAKE_PSQL_HANGS" => "closeyourit_queue" })

      expect(status).to be_success
      expect(output).to be_empty
      expect(budgets).to eq([ 5 ] * 18 + [ 1 ])
      expect(connect_timeouts).to eq(budgets)
      expect(attempts("closeyourit")).to eq(1)
      expect(elapsed).to eq(120)
      expect(calls).to eq(expected_calls)
    end
  end

  context "web" do
    let(:command) { web_command }
    let(:expected_calls) { [ "rails db:prepare", "rails db:seed", "started thrust ./bin/rails server" ] }
    let(:failure) { { "FAKE_PREPARE_FAILS" => "1" } }
    let(:error) { "prepare failed" }

    include_examples "database wait"
  end

  context "worker" do
    let(:command) { worker_command }
    let(:expected_calls) { [ "started bundle exec rake solid_queue:start" ] }
    let(:failure) { { "FAKE_WORKER_FAILS" => "1" } }
    let(:error) { "worker failed" }

    include_examples "database wait"
  end

  it "leaves unrelated commands alone" do
    output, status = boot(%w[./bin/rails console], ready_after: 121)

    expect(status).to be_success
    expect(lines("attempts")).to be_empty
    expect(calls).to eq([ "rails console" ])
    expect(output).to be_empty
  end
end
