# frozen_string_literal: true

require "rails_helper"

# CYRA-1474 — a database error aborts the transaction the job runs in: the retry must still be saved.
RSpec.describe "Retry after a database error in an AI job" do
  include ActiveJob::TestHelper

  before do
    stub_const("AbortedTransactionProbeJob", Class.new(ApplicationJob) do
      class << self
        attr_accessor :before_failure, :failure_sql, :failure
      end
      wait_out_ai_outage

      def perform(_marker)
        self.class.before_failure&.call
        ActiveRecord::Base.connection.execute(self.class.failure_sql) if self.class.failure_sql
        raise self.class.failure if self.class.failure
      end
    end)
  end

  it "schedules another attempt instead of losing the job" do
    AbortedTransactionProbeJob.failure_sql = "DO $$ BEGIN RAISE EXCEPTION 'deadlock' USING ERRCODE = '40P01'; END $$"

    expect { AbortedTransactionProbeJob.perform_now("a") }.to have_enqueued_job(AbortedTransactionProbeJob).with("a")
    expect(Ai::WorkItem.sole.state).to eq("retrying")
  end

  it "keeps what the job wrote before an error that left the transaction healthy" do
    AbortedTransactionProbeJob.before_failure = -> { create(:organization, name: "Kept") }
    AbortedTransactionProbeJob.failure = AppError.new("later", code: "R503-LLM-001", status: :service_unavailable)

    AbortedTransactionProbeJob.perform_now("b")

    expect(Organizations::Organization.exists?(name: "Kept")).to be(true)
  end
end
