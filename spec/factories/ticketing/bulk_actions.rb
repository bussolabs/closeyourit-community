# frozen_string_literal: true

FactoryBot.define do
  factory :ticket_bulk_action, class: "Ticketing::BulkAction" do
    organization { FactoryReuse.organization }
    actor do
      create(:account).tap { |account| create(:membership, account:, organization:, role: :member) }
    end
    kind { :close }
    entries { [] }
  end
end
