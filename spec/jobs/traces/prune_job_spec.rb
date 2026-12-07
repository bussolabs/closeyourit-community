# frozen_string_literal: true

require "rails_helper"

RSpec.describe Traces::PruneJob, type: :job do
  let(:project) { create(:project) }
  let(:payload) do
    { "resourceSpans" => [ { "scopeSpans" => [ { "spans" => [ { "traceId" => "a" * 32, "spanId" => "b" * 16, "startTimeUnixNano" => "1", "endTimeUnixNano" => "2" } ] } ] } ] }
  end

  def trace_ids(range)
    range.map { |index| format("%032x", index + 1) }
  end

  def ingest(trace_ids, span_id: "b" * 16)
    spans = trace_ids.map { |trace_id| { "traceId" => trace_id, "spanId" => span_id, "startTimeUnixNano" => "1", "endTimeUnixNano" => "2" } }
    Traces::Ingest::Record.call(project: project, payload: { "resourceSpans" => [ { "scopeSpans" => [ { "spans" => spans } ] } ] })
  end

  def statements_of_a_run
    statements = []
    subscriber = ->(_name, _start, _finish, _id, data) { statements << data[:sql] unless data[:name] == "SCHEMA" }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { described_class.perform_now }
    statements
  end

  it "prunes by first arrival and marks surviving traces incomplete before removing empty traces" do
    travel_to 20.days.ago do
      Traces::Ingest::Record.call(project: project, payload: payload)
    end
    child = payload.deep_dup
    child["resourceSpans"][0]["scopeSpans"][0]["spans"][0].merge!("spanId" => "c" * 16, "parentSpanId" => "b" * 16)
    Traces::Ingest::Record.call(project: project, payload: child)
    Traces::Ingest::Record.call(project: project, payload: payload)
    described_class.perform_now
    trace = project.traces.sole
    expect(trace.retained_spans_count).to eq(1)
    expect(trace.expired_spans_count).to eq(1)
    expect(trace.topology).to include(completeness: "incomplete", root_present: false, missing_parent_count: 1)
    travel 15.days do
      described_class.perform_now
      expect(project.traces.count).to eq(0)
      expect(project.trace_spans.count).to eq(0)
    end
  end

  # CYRA-1271 — AC-3: le istruzioni sul database non crescono con il numero di tracce scadute.
  it "prunes expired traces in batches: 5 or 20 traces cost the same statements" do
    described_class.perform_now # first run creates the global settings row: keep it out of the count
    travel_to(20.days.ago) { ingest(trace_ids(0...5)) }
    few = statements_of_a_run
    travel_to(20.days.ago) { ingest(trace_ids(5...25)) }
    many = statements_of_a_run

    expect(project.traces.count).to eq(0)
    expect(project.trace_spans.count).to eq(0)
    expect(many.size).to eq(few.size)
  end

  # CYRA-1271 — AC-4: rimaste contate davvero (anche se il valore salvato era sbagliato), scadute sommate.
  it "keeps retained and expired counts right for every trace of the batch" do
    kept = trace_ids(0...2)
    gone = trace_ids(2...3)
    travel_to(20.days.ago) { ingest(kept + gone) }
    ingest(kept, span_id: "c" * 16)
    project.traces.find_by!(trace_id: kept.first).update_columns(retained_spans_count: 7, expired_spans_count: 2)

    described_class.perform_now

    first, second = kept.map { |trace_id| project.traces.find_by!(trace_id: trace_id) }
    expect([ first.retained_spans_count, first.expired_spans_count ]).to eq([ 1, 3 ])
    expect([ second.retained_spans_count, second.expired_spans_count ]).to eq([ 1, 1 ])
    expect(project.traces.where(trace_id: gone)).to be_empty
    expect(project.trace_spans.count).to eq(2)
  end

  it "resolves project then organization then global retention and validates bounds" do
    Settings::Global.instance.update!(traces_retention_days: 12)
    expect(Traces::Retention.for(project)).to eq(12)
    project.organization.update!(traces_retention_days: 30)
    expect(Traces::Retention.for(project)).to eq(30)
    project.update!(traces_retention_days: 365)
    expect(Traces::Retention.for(project)).to eq(365)
    [ project, project.organization, Settings::Global.instance ].each do |model|
      [ 0, 366, 1.5, "invalid" ].each do |invalid|
        model.traces_retention_days = invalid
        expect(model).not_to be_valid
      end
    end
  end
end
