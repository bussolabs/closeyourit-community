FactoryBot.define do
  factory :push_device, class: "PushNotifications::Device" do
    account
    platform { :ios }
    sequence(:token) { |n| format("%064x", n) }
    name { "iPhone" }
    last_registered_at { Time.current }

    trait :android do
      platform { :android }
      sequence(:token) { |n| "fcm-token-#{n}" }
      name { "Pixel" }
    end
  end
end
