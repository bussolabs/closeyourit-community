# frozen_string_literal: true

FactoryBot.define do
  factory :ticket_lease, class: "Ticketing::Lease" do
    ticket
    account
    sequence(:run_id) { |n| "cli:run-#{n}" }
    expires_at { 1.hour.from_now }
  end
end
