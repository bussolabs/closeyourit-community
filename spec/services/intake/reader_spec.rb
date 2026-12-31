# frozen_string_literal: true

require "rails_helper"

RSpec.describe Intake::Reader do
  let(:membership) { create(:membership) }
  let(:source) { PersonalActionSource.create!(membership:, provider:, authorization: saved.to_json) }
  let(:saved) { { client: "client", access_token: "open", refresh_token: "r", expires: 1.hour.from_now.to_i } }
  let(:titles) { described_class.new(source).call.values }

  def answer(url, body, status: 200)
    stub_request(:get, url).with(query: hash_including({}), headers: { "Authorization" => "Bearer open" })
                           .to_return(status:, body: body.is_a?(String) ? body : body.to_json)
  end

  def mail(text) = { mimeType: "text/plain", body: { data: Base64.urlsafe_encode64(text) } }

  describe "Gmail" do
    let(:provider) { "gmail" }

    it "reads only the newest message and ignores the quoted reply" do
      answer(described_class::GMAIL, { threads: [ { id: "t1" } ] })
      answer("#{described_class::GMAIL}/t1", { messages: [ { payload: mail("TODO: Older") },
                                                           { payload: mail("TODO: Publish results\nOn Monday Ann wrote:\nTODO: Quoted") } ] })
      expect(titles).to eq([ "Publish results" ])
    end

    it "finds nothing in an empty inbox" do
      answer(described_class::GMAIL, {})
      expect(titles).to be_empty
    end

    it "never builds an address from an unexpected thread id" do
      answer(described_class::GMAIL, { threads: [ { id: "../../profile" } ] })
      expect { titles }.to raise_error(Intake::Transport::Error)
    end

    it "refuses a thread without a readable message" do
      answer(described_class::GMAIL, { threads: [ { id: "t1" } ] })
      answer("#{described_class::GMAIL}/t1", { messages: [] })
      expect { titles }.to raise_error(Intake::Transport::Error)
    end

    it "marks the source as failed when Google refuses or answers with something else" do
      answer(described_class::GMAIL, "denied", status: 401)
      Intake::SyncJob.perform_now(source.id)
      expect(source.reload).to be_failed
      source.update!(failed: false)
      answer(described_class::GMAIL, "<html>")
      Intake::SyncJob.perform_now(source.id)
      expect(source.reload).to be_failed
    end

    it "saves the actions found and skips a source that is gone, disconnected or not a person's" do
      answer(described_class::GMAIL, { threads: [ { id: "t1" } ] })
      answer("#{described_class::GMAIL}/t1", { messages: [ { payload: mail("TODO: Review changes") } ] })
      Intake::SyncJob.perform_now(source.id)
      expect(source.reload.items.values).to eq([ "Review changes" ])
      expect(source).not_to be_failed
      source.update!(authorization: nil, previews: nil)
      Intake::SyncJob.perform_now(source.id)
      Intake::SyncJob.perform_now(SecureRandom.uuid)
      expect(source.reload.items).to be_empty
    end
  end

  describe "Google Calendar" do
    let(:provider) { "calendar" }

    it "reads descriptions and skips cancelled events" do
      answer(described_class::CALENDAR, { items: [ { id: "a", description: "TODO: Prepare agenda" }, { id: "b" },
                                                   { id: "c", status: "cancelled", description: "TODO: Gone" } ] })
      expect(titles).to eq([ "Prepare agenda" ])
    end
  end

  describe "Plaud" do
    let(:provider) { "plaud" }

    def tools(files, note, error: false)
      allow(Coworkers::Mcp).to receive(:call_tool) do |connection, name, *|
        expect(connection.token).to eq("open")
        { error:, text: name == "list_files" ? files.to_json : note }
      end
    end

    it "accepts the list shapes Plaud uses and notes as text or nested data" do
      note = { note_list: [ { content: "TODO: Call the office" }, { summary: "Nothing", data: 3 } ] }.to_json
      file = { file_id: "f1" }
      [ [ file ], { files: [ file ] }, { file_list: [ { id: "f1" } ] }, { data: { items: [ file ] } } ].each do |shape|
        tools(shape, note)
        expect(described_class.new(source).call.values).to eq([ "Call the office" ])
      end
      tools([ file ], "TODO: Plain note")
      expect(titles).to eq([ "Plain note" ])
    end

    it "refuses unusable lists and tool errors" do
      [ { data: { other: 1 } }, [ "f1" ] ].each do |shape|
        tools(shape, "")
        expect { described_class.new(source).call }.to raise_error(Intake::Transport::Error)
      end
      tools([], "", error: true)
      expect { described_class.new(source).call }.to raise_error(Intake::Transport::Error)
      allow(Coworkers::Mcp).to receive(:call_tool).and_return({ error: false, text: "not a list" })
      expect { described_class.new(source).call }.to raise_error(Intake::Transport::Error)
    end
  end
end
