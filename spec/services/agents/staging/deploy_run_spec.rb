# frozen_string_literal: true

require "rails_helper"

# CYRA-1294 — the trial release counts only when its deploy and its smoke check both finished well.
RSpec.describe Agents::Staging::DeployRun do
  let(:client) { instance_double(Github::Client) }

  def job(name, conclusion) = { "name" => name, "conclusion" => conclusion }

  def runs(*list)
    allow(client).to receive(:workflow_runs).with(7, "acme/api", "c" * 40)
      .and_return(list.each_with_index.map { |(conclusion, _), index| { "head_sha" => "c" * 40, "id" => index, "conclusion" => conclusion } })
    list.each_with_index do |(_, jobs), index|
      allow(client).to receive(:workflow_run_jobs).with(7, "acme/api", index, filter: "all").and_return(jobs)
    end
  end

  def outcome = described_class.outcome(client:, installation: 7, repository: "acme/api", commit: "c" * 40)

  it "is released when the deploy and the smoke check both succeeded" do
    runs([ "success", [ job("ci / deploy-staging", "success"), job("ci / smoke-staging", "success") ] ])

    expect(outcome).to eq(:released)
  end

  it "is pending while no run holds the two jobs" do
    runs([ "success", [ job("ci / lint", "success") ] ])

    expect(outcome).to eq(:pending)
  end

  it "is pending while the jobs are still running" do
    runs([ nil, [ job("ci / deploy-staging", "success"), job("ci / smoke-staging", nil) ] ])

    expect(outcome).to eq(:pending)
  end

  it "is pending when the two jobs were skipped in a green run" do
    runs([ "success", [ job("ci / deploy-staging", "skipped"), job("ci / smoke-staging", "skipped") ] ])

    expect(outcome).to eq(:pending)
  end

  it "is failed when the smoke check failed" do
    runs([ "failure", [ job("ci / deploy-staging", "success"), job("ci / smoke-staging", "failure") ] ])

    expect(outcome).to eq(:failed)
  end

  it "is released when a later run went fine after a cancelled one" do
    runs([ "cancelled", [ job("ci / deploy-staging", "cancelled"), job("ci / smoke-staging", "skipped") ] ],
         [ "success", [ job("ci / deploy-staging", "success"), job("ci / smoke-staging", "success") ] ])

    expect(outcome).to eq(:released)
  end

  it "is pending when the commit has no run at all" do
    runs

    expect(outcome).to eq(:pending)
  end

  # CYRA-1424 — when the trial release went through: the end of its smoke check, read from GitHub.
  describe ".read" do
    def done(name, at) = job(name, "success").merge("completed_at" => at)

    def reading = described_class.read(client:, installation: 7, repository: "acme/api", commit: "c" * 40)

    it "says when the later of the two steps finished" do
      runs([ "success", [ done("ci / deploy-staging", "2026-12-14T16:40:00Z"),
                          done("ci / smoke-staging", "2026-12-14T16:43:17Z") ] ])

      expect(reading).to have_attributes(outcome: :released, released_at: Time.zone.parse("2026-12-14T16:43:17Z"))
    end

    it "counts the first of two releases of the same commit" do
      runs([ "success", [ done("ci / deploy-staging", "2026-12-14T17:10:00Z"),
                          done("ci / smoke-staging", "2026-12-14T17:12:00Z") ] ],
           [ "success", [ done("ci / deploy-staging", "2026-12-14T16:40:00Z"),
                          done("ci / smoke-staging", "2026-12-14T16:43:17Z") ] ])

      expect(reading.released_at).to eq(Time.zone.parse("2026-12-14T16:43:17Z"))
    end

    it "never pairs successful steps across attempts" do
      runs([ "failure", [ job("deploy-staging", "success").merge("run_attempt" => 1),
                          job("smoke-staging", "success").merge("run_attempt" => 2) ] ])

      expect(outcome).to eq(:failed)
    end

    it "keeps a successful earlier attempt despite a cancelled rerun" do
      runs([ "cancelled", [ done("deploy-staging", "2026-12-14T16:40:00Z").merge("run_attempt" => 1),
                            done("smoke-staging", "2026-12-14T16:43:17Z").merge("run_attempt" => 1),
                            job("deploy-staging", "cancelled").merge("run_attempt" => 2) ] ])

      expect(reading.released_at).to eq(Time.zone.parse("2026-12-14T16:43:17Z"))
    end

    it "ignores a run returned with another SHA" do
      allow(client).to receive(:workflow_runs).and_return([ { "id" => 1, "head_sha" => "d" * 40 } ])
      expect(outcome).to eq(:pending)
    end

    it "takes no time from a failed run" do
      runs([ "failure", [ done("ci / deploy-staging", "2026-12-14T16:40:00Z"),
                          job("ci / smoke-staging", "failure").merge("completed_at" => "2026-12-14T16:43:17Z") ] ])

      expect(reading).to have_attributes(outcome: :failed, released_at: nil)
    end

    it "has no time when GitHub does not say when the steps finished" do
      runs([ "success", [ job("ci / deploy-staging", "success"), job("ci / smoke-staging", "success") ] ])

      expect(reading).to have_attributes(outcome: :released, released_at: nil)
    end
  end
end
