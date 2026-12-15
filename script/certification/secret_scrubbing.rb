# frozen_string_literal: true

require "json"
require "digest"
require "set"
require_relative "../../app/services/application_service"
require_relative "../../app/services/ingest/pii_scrubbing"
require_relative "../../app/services/ingest/queue_scrubbing"
require_relative "../../app/services/ingest/payload_cleaning"
require_relative "../../app/services/errors/ingest/scrub"
require_relative "../../app/services/servers/ingest/scrub"
require_relative "../../app/services/metrics/ingest/scrubbing"
require_relative "../../app/services/metrics/ingest/scrub"

root = File.expand_path("../..", __dir__)
manifest = JSON.parse(File.read(File.join(root, "spec/fixtures/ingest/secret_scrubbing_manifest.json")))
path = File.join(root, manifest.fetch("path"))
abort "Fixture checksum mismatch" unless Digest::SHA256.file(path).hexdigest == manifest.fetch("sha256")
cases = JSON.parse(File.read(path, encoding: "UTF-8")).fetch("cases")
abort "Fixture count mismatch" unless cases.size == manifest.fetch("case_count")
scrubber = Class.new { include Ingest::PiiScrubbing }.new
cases.each do |sample|
  actual = scrubber.scrub_message(sample.fetch("input").join)
  abort "Contract mismatch: #{sample.fetch('name')}" unless actual == sample.fetch("expected")
  abort "Unstable placeholder: #{sample.fetch('name')}" unless scrubber.scrub_message(actual) == actual
  error = Errors::Ingest::Scrub.call(payload: { "details" => [ sample.fetch("input").join ] })
  abort "Error mismatch: #{sample.fetch('name')}" unless error.fetch("details") == [ actual ]
end
key = "ghp_#{'0' * 32}FAKE"
metric = Metrics::Ingest::Scrub.call(payload: { "sql" => "SELECT 1 /* #{key} */ -- #{key}", "details" => [ key ] })
abort "SQL secret fragments retained" unless metric.fetch("sql") == "SELECT <n> /* [FILTERED:github_token] */ -- [FILTERED:github_token]"
abort "Metric scrub is not stable" unless Metrics::Ingest::Scrub.call(payload: metric) == metric
server = Servers::Ingest::Scrub.call(payload: { "journal" => [ { "m" => "#{key} /home/person/app.rb:12" } ] })
abort "Server text not scrubbed" unless server == { "journal" => [ { "m" => "[FILTERED:github_token] ~/app.rb:12" } ] }
abort "Server scrub is not stable" unless Servers::Ingest::Scrub.call(payload: server) == server
limit = Ingest::PiiScrubbing::SECRET_SCAN_MAX_BYTES
inputs = [ "x" * (limit + 1), "x" * (limit - 10) + " ghp_" + "0" * 36,
           "é" * limit, ("-----BEGIN " + "PRIVATE KEY-----\n") * limit ]
started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
100.times do
  inputs.each do |input|
    abort "Unscanned content retained" unless scrubber.scrub_message(input) == "[FILTERED:scan_limit]"
  end
end
elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
abort "Boundary text changed" unless scrubber.scrub_message("x" * limit) == "x" * limit
started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
10.times do
  abort "Incomplete private blocks retained" unless scrubber.scrub_message("-----BEGIN PRIVATE KEY-----\n" * 1000) == "[FILTERED:private_key]"
  harmless = "-----BEGIN " * 5000
  abort "Incomplete harmless candidates changed" unless scrubber.scrub_message(harmless) == harmless
end
scan_elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
puts JSON.generate(cases: cases.size, sha256: manifest.fetch("sha256"), oversized_checks: 400,
                   oversized_seconds: elapsed, incomplete_checks: 20, incomplete_seconds: scan_elapsed)
