# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Nightly embedding scans", type: :job do
  it "uses the same first inbound message when timestamps tie" do
    request = create(:helpdesk_request)
    time = 1.hour.ago
    %w[ffffffff fffffff0].each do |prefix|
      create(:helpdesk_message, request: request, id: "#{prefix}-0000-4000-8000-000000000001",
                                created_at: time, body: prefix)
    end
    expect(Helpdesk::EmbeddingText.call(request: request.reload)).to eq("fffffff0")
    request.update_columns(embedding: basis_vector(0), embedding_checksum: Helpdesk::EmbeddingText.checksum(request: request))
    expect { Helpdesk::BackfillEmbeddingsJob.perform_now }.not_to have_enqueued_job
  end

  [
    [ Ticketing, :ticket, :ticket ],
    [ Errors, :error_group, :group ],
    [ Ideas, :idea, :idea ],
    [ Helpdesk, :helpdesk_request, :request ],
    [ Knowledge, :knowledge_page, :page ],
    [ Wikitech, :wikitech_entry, :entry ]
  ].each do |domain, factory, argument|
    it "checks #{domain} in batches without fetching vectors or entire records" do
      records = create_list(factory, 4)
      records.each do |record|
        if domain == Helpdesk
          create(:helpdesk_message, request: record, direction: :outbound)
          create(:helpdesk_message, request: record, body: "First question")
          create(:helpdesk_message, request: record, body: "Second question")
        end
        checksum = domain::EmbeddingText.checksum(**{ argument => record.reload })
        record.update_columns(embedding: basis_vector(0), embedding_checksum: checksum)
      end

      statements = []
      capture = ->(event) { statements << event.payload[:sql] if event.payload[:sql].start_with?("SELECT") }
      ActiveSupport::Notifications.subscribed(capture, "sql.active_record") do
        expect { domain::BackfillEmbeddingsJob.perform_now }.not_to have_enqueued_job
      end
      query = statements.find { |sql| sql.include?(%(FROM "#{records.first.class.table_name}")) }
      expect(query).to match(/embedding"? IS NOT NULL/i)
      expect(query).not_to include(".*")
      if domain == Helpdesk
        messages = statements.grep(/FROM "helpdesk_messages"/).sole
        expect(messages).to include("DISTINCT ON")
        expect(messages).not_to include(".*")
      end
    end
  end
end
