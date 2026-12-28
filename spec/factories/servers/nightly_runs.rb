# frozen_string_literal: true

FactoryBot.define do
  factory :server_nightly_run, class: "Servers::NightlyRun" do
    host factory: :server_host
    organization { host.organization }
    night { Time.zone.today }
    status { :running }

    trait :stopped do
      status { :stopped }
      reason { "services_failed" }
      reason_count { 1 }
      finished_at { Time.current }
    end
  end
end
