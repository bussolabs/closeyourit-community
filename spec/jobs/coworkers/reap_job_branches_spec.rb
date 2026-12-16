# frozen_string_literal: true

require "rails_helper"

RSpec.describe Coworkers::ReapJob do
  let(:account) { create(:account) }
  let(:organization) { create(:organization) }
  let(:puck) { new_puck }

  # One Puck has at most one active run per kind.
  def new_puck = Coworkers::Puck.create!(account: account, organization: organization, name: "Researcher", instructions: "Cite sources")

  before { allow(Coworkers).to receive(:enabled?).and_return(true) }

  %i[reaper admission].each do |path|
    [ 599, 600, 601 ].each do |age|
      it "uses the shared ten-minute boundary at #{age} seconds via #{path}" do
        travel_to Time.utc(2026, 11, 22, 12) do
          allow(Coworkers).to receive(:remote?).and_return(true)
          run = puck.runs.create!(kind: "chat", input: "Waiting", created_at: age.seconds.ago)
          if path == :reaper
            described_class.perform_now
          else
            Coworkers::Start.call(puck: new_puck, kind: "chat", input: "New")
          end
          expect(run.reload.status).to eq(age > 600 ? "interrupted" : "queued")
          expect(run.error_code).to eq(age > 600 ? Coworkers::Limits::QUEUE_EXPIRED : nil)
        end
      end
    end

    it "honors a voluntary stop ahead of queue expiry via #{path}" do
      allow(Coworkers).to receive(:remote?).and_return(true)
      run = puck.runs.create!(kind: "chat", input: "Stop", created_at: 11.minutes.ago, stop_requested: true)
      if path == :reaper
        described_class.perform_now
      else
        Coworkers::Start.call(puck: new_puck, kind: "chat", input: "New")
      end
      expect(run.reload).to have_attributes(status: "stopped", error_code: nil)
    end
  end

  it "does nothing when runs execute locally" do
    allow(Coworkers).to receive(:remote?).and_return(false)
    run = puck.runs.create!(kind: "chat", input: "Hello", stop_requested: true)
    described_class.perform_now
    expect(run.reload.status).to eq("queued")
  end

  it "stops runs asked to stop and closes runs queued past the one queue timeout as queue full" do
    allow(Coworkers).to receive(:remote?).and_return(true)
    stopped = puck.runs.create!(kind: "chat", input: "Stop", stop_requested: true)
    stale = new_puck.runs.create!(kind: "chat", input: "Stale", created_at: 11.minutes.ago)
    waiting = new_puck.runs.create!(kind: "chat", input: "Waiting", created_at: 6.minutes.ago)
    described_class.perform_now
    expect(stopped.reload).to have_attributes(status: "stopped", error_code: nil)
    expect(stale.reload).to have_attributes(status: "interrupted", error_code: Coworkers::Limits::QUEUE_EXPIRED)
    expect(waiting.reload.status).to eq("queued")
  end

  it "keeps a lost worker lease an interrupted run, not a full queue" do
    allow(Coworkers).to receive(:remote?).and_return(true)
    run = puck.runs.create!(kind: "chat", input: "Lost", status: "running", started_at: 1.minute.ago, lease_expires_at: 1.second.ago)
    described_class.perform_now
    expect(run.reload).to have_attributes(status: "interrupted", error_code: "runtime_interrupted")
  end

  it "tells the person in the chat bubble that the queue was full and to try again" do
    allow(Coworkers).to receive(:remote?).and_return(true)
    run = puck.runs.create!(kind: "chat", input: "Hello", created_at: 11.minutes.ago)
    described_class.perform_now
    html = I18n.with_locale(:it) { ApplicationController.render(partial: "member/coworkers/run", locals: { run: run.reload, puck: puck }) }
    expect(html).to include("Coda piena", "La coda era piena", "Riprova")
    expect(html).not_to include(I18n.t("member.coworkers.status.interrupted", locale: :it), I18n.t("member.coworkers.run_failed", locale: :it))
  end

  it "shows the same queue-full reason on a task card and on an approved task's progress" do
    allow(Coworkers).to receive(:remote?).and_return(true)
    run = puck.runs.create!(kind: "task", input: "Research", created_at: 11.minutes.ago)
    described_class.perform_now
    run.reload
    %w[task_card task_progress].each do |partial|
      html = I18n.with_locale(:en) { ApplicationController.render(partial: "member/coworkers/#{partial}", locals: { run: run, puck: puck }) }
      expect(html).to include("Queue full", "The queue was full")
      expect(html).not_to include("Interrupted", I18n.t("member.coworkers.run_failed", locale: :en))
    end
  end
end
