# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Local team navigation", type: :request do
  let(:organization) { create(:organization) }
  let(:password) { SecureRandom.hex(16) + "Aa1!" }
  let(:account) { create(:account, password:, password_confirmation: password) }
  let!(:membership) { create(:membership, organization:, account:, role: :owner) }

  around do |example|
    previous = ENV["COWORKERS_ENABLED"]
    ENV["COWORKERS_ENABLED"] = "true"
    example.run
  ensure
    ENV["COWORKERS_ENABLED"] = previous
  end

  def navigation
    post login_path, params: { email: account.email, password: }
    get member_coworkers_path
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).at_css('[data-test="coworkers-sidebar"]')
  end

  it "pins the director under chats without requiring a personal Puck" do
    host! "127.0.0.1"
    menu = navigation
    expect(menu.at_css('[data-test="coworkers-favorites"] a')&.[]("href")).to eq(member_coworker_chat_path(channel: "director"))
    expect(menu.css("a").map { |link| link["href"] }).to include(member_coworker_hierarchy_path(view: "all"), member_coworker_office_path)
  end

  it "leaves hosted navigation unchanged" do
    expect(navigation.at_css('[data-test="coworkers-favorites"]')).to be_nil
  end
end
