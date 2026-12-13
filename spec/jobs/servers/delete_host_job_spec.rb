# frozen_string_literal: true

require "rails_helper"

# CYRA-1398 — the history of a deleted server goes here, in batches, outside the request.
RSpec.describe Servers::DeleteHostJob, type: :job do
  let(:host) { create(:server_host, :up) }
  let(:organization) { host.organization }

  def create_history
    2.times { |index| create(:server_sample, host:, recorded_at: (index + 1).days.ago) }
    create(:server_container_sample, host:)
    Servers::SampleRollup.create!(host:, organization:, bucket_at: 90.days.ago.beginning_of_hour, samples_count: 60)
    create(:server_journal_entry, host:, organization:)
    create(:server_action, host:, organization:)
  end

  it "runs in the long jobs lane, one run per server" do
    expect(described_class.new.queue_name).to eq("batch")
    expect(described_class.concurrency_limit).to eq(1)
    expect(described_class.concurrency_on_conflict).to eq(:discard)
    expect(described_class.new(host.id).concurrency_key).not_to eq(described_class.new(create(:server_host).id).concurrency_key)
  end

  it "deletes metrics, container samples, hourly averages, logs, actions and then the server" do
    create_history
    other = create(:server_sample, host: create(:server_host, organization:))
    Servers::RequestDeletion.call(host:)
    stub_const("#{described_class}::BATCH_SIZE", 1)

    described_class.perform_now(host.id)

    expect(Servers::Host.exists?(host.id)).to be(false)
    described_class::HISTORY.each { |model| expect(model.where(host_id: host.id)).to be_empty }
    expect(Servers::Sample.exists?(other.id)).to be(true)
  end

  it "resumes from what is left when a run stops halfway" do
    create_history
    Servers::RequestDeletion.call(host:)
    allow(Servers::Journal::Entry).to receive(:where).and_raise(ActiveRecord::QueryCanceled)

    expect { described_class.new.perform(host.id) }.to raise_error(ActiveRecord::QueryCanceled)
    expect(Servers::Sample.where(host_id: host.id)).to be_empty
    expect(Servers::Host.exists?(host.id)).to be(true)

    allow(Servers::Journal::Entry).to receive(:where).and_call_original
    described_class.new.perform(host.id)

    expect(Servers::Host.exists?(host.id)).to be(false)
    expect(Servers::Journal::Entry.where(host_id: host.id)).to be_empty
  end

  it "retries a batch cut by the statement timeout" do
    Servers::RequestDeletion.call(host:)
    allow(Servers::Sample).to receive(:where).and_raise(ActiveRecord::QueryCanceled)

    expect { described_class.perform_now(host.id) }.to have_enqueued_job(described_class).with(host.id)
  end

  it "sweeps the rows an ingest wrote while it ran, together with the server" do
    Servers::RequestDeletion.call(host:)
    allow(host).to receive(:destroy!).and_wrap_original do |original|
      create(:server_sample, host:, recorded_at: 1.minute.ago)
      original.call
    end
    allow(Servers::Host).to receive(:find_by).with(id: host.id).and_return(host)

    described_class.perform_now(host.id)

    expect(Servers::Sample.where(host_id: host.id)).to be_empty
    expect(Servers::Host.exists?(host.id)).to be(false)
  end

  it "does nothing for a server already gone or never marked" do
    create(:server_sample, host:)

    expect { described_class.perform_now(host.id) }.not_to change(Servers::Sample, :count)
    expect(Servers::Host.exists?(host.id)).to be(true)
    expect { described_class.perform_now(SecureRandom.uuid) }.not_to raise_error
  end
end
