# frozen_string_literal: true

# CYRA-1135 — a reviewer's note on delivered lines, unsent: the way it is born.
FactoryBot.define do
  factory :ticket_review_note, class: "Ticketing::ReviewNote" do
    transient { organization { FactoryReuse.organization } }

    ticket { create(:ticket, organization: organization) }
    author do
      create(:account).tap do |account|
        create(:membership, account: account, organization: ticket.project.organization, role: :member)
      end
    end
    path { "app/models/widget.rb" }
    start_line { 3 }
    end_line { 3 }
    head_sha { "d" * 40 }
    sequence(:body) { |n| "Note #{n}: rename this method." }
  end
end
