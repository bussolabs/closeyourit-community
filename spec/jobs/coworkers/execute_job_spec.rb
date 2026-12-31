require "rails_helper"

RSpec.describe Coworkers::ExecuteJob do
  let(:organization) { create(:organization) }
  let(:account) { create(:account) }
  let!(:member) { create(:membership, account: account, organization: organization, role: :owner) }
  let(:puck) { Coworkers::Puck.create!(account: account, organization: organization, name: "Researcher", instructions: "Cite sources") }
  let(:run) { Coworkers::Start.call(puck: puck, kind: "chat", input: "Hello") }
  let(:reply) { instance_double(Coworkers::Reply, call: "Hello Sam") }

  before do
    allow(Coworkers).to receive(:enabled?).and_return(true)
    allow(Coworkers::Reply).to receive(:new).and_return(reply)
  end

  it "saves the answer of the Puck" do
    described_class.perform_now(run.id)

    expect(run.reload).to have_attributes(status: "completed", output: "Hello Sam", error_code: nil)
    expect(run.ended_at).to be_present
    expect(Coworkers::Reply).to have_received(:new).with(run: run, context: hash_including("request" => "Hello"))
  end

  it "does not launch stopped queued work" do
    run.update!(stop_requested: true)
    described_class.perform_now(run.id)
    expect(run.reload.status).to eq("stopped")
    expect(Coworkers::Reply).not_to have_received(:new)
  end

  it "never replays a completed run when a job is delivered twice" do
    run.update!(status: "completed", output: "Existing answer")
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(output: "Existing answer", started_at: nil)
  end

  it "keeps what was already written when the person stops the answer" do
    allow(reply).to receive(:call) do
      run.class.find(run.id).update!(output: "Half", stop_requested: true)
      raise Coworkers::Reply::Stopped
    end
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(status: "stopped", output: "Half")
  end

  it "marks a run the AI could not answer as failed and logs only the code" do
    allow(reply).to receive(:call).and_raise(Ai::Llm::Client::Error.new("private words", code: "R502-LLM-001"))
    allow(Rails.logger).to receive(:warn)
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(status: "failed", error_code: "runtime_failed")
    expect(Rails.logger).to have_received(:warn).with("[coworkers] run #{run.id} failed: R502-LLM-001")
  end

  it "fails the run and reports the defect on an unexpected error" do
    allow(reply).to receive(:call).and_raise(ArgumentError)
    expect { described_class.new.perform(run.id) }.to raise_error(ArgumentError)
    expect(run.reload).to have_attributes(status: "failed", error_code: "runtime_unavailable")
  end

  it "leaves a run closed elsewhere as it is" do
    allow(reply).to receive(:call) do
      run.class.find(run.id).update!(status: "interrupted")
      "Too late"
    end
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(status: "interrupted", output: "")
  end

  it "honours a stop that arrives after the last check of the answer" do
    allow(reply).to receive(:call) do
      run.class.find(run.id).request_stop!
      "Too late"
    end
    described_class.perform_now(run.id)
    expect(run.reload).to have_attributes(status: "stopped", output: "")
  end

  it "waits in a lane of its own, never behind the nightly batches" do
    expect(described_class.new.queue_name).to eq("coworkers")
  end

  describe "on a public site" do
    before do
      allow(Coworkers).to receive_messages(remote?: true, worker_organization_id: organization.id, worker_account_ids: [ account.id ])
    end

    it "answers who the site allows" do
      described_class.perform_now(run.id)
      expect(run.reload.status).to eq("completed")
    end

    it "stops when the person left the organization while the run waited" do
      run
      member.destroy!
      described_class.perform_now(run.id)
      expect(run.reload.status).to eq("stopped")
      expect(Coworkers::Reply).not_to have_received(:new)
    end
  end

  describe "when the right to an answer ends on a public site" do
    before do
      allow(Coworkers).to receive_messages(remote?: true, worker_organization_id: organization.id, worker_account_ids: [ account.id ])
    end

    it "does not start for a suspended organization" do
      run
      organization.update!(suspended_at: Time.current)
      described_class.perform_now(run.id)
      expect(run.reload.status).to eq("stopped")
      expect(Coworkers::Reply).not_to have_received(:new)
    end

    it "drops the answer when the person leaves while it is written" do
      allow(reply).to receive(:call) do
        run.class.find(run.id).update!(output: "Private")
        member.destroy!
        "Private data"
      end
      described_class.perform_now(run.id)
      expect(run.reload).to have_attributes(status: "stopped", output: "")
    end

    it "sends no written text to the chat channel of a person who left" do
      run.update!(channel: "slack", channel_ref: { "channel" => "C1", "thread_ts" => "1" })
      allow(Coworkers::Slack).to receive(:post)
      allow(reply).to receive(:call) do
        run.class.find(run.id).update!(output: "Private")
        member.destroy!
        raise Coworkers::Reply::Stopped
      end
      described_class.perform_now(run.id)
      expect(Coworkers::Slack).not_to have_received(:post).with(hash_including(text: include("Private")))
    end
  end

  it "broadcasts linked task progress into both history and its originating chat" do
    task = puck.runs.create!(kind: "task", input: "Research", proposal_run: run)
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
    task.publish
    expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with(anything, hash_including(target: "coworker_run_#{task.id}")).twice
    expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with(anything, hash_including(target: "coworker_run_#{run.id}")).twice
  end
end
