# frozen_string_literal: true

require "rails_helper"

# CYRA-657 — the ways NOT to decide now: skip, put off until tomorrow, go back. None of them decides anything.
RSpec.describe "Member::Home::Cards", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let(:project) { create(:project, organization: org) }
  let(:in_review) { create(:ticket_status, :in_review, organization: org) }

  before { create(:membership, account: owner, organization: org, role: :owner) }

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def html = Nokogiri::HTML(response.body)

  def review_ticket(waiting_since: 2.days.ago)
    create(:ticket, organization: org, project:, status: in_review, reviewer: owner)
      .tap { |ticket| ticket.update_column(:updated_at, waiting_since) }
  end

  # A ticket in review of another organization: this account must not even learn that it exists.
  def foreign_ticket
    other_org = create(:organization)
    create(:ticket, organization: other_org, status: create(:ticket_status, :in_review, organization: other_org),
                    reviewer: create(:membership, organization: other_org).account)
  end

  def shown_code
    get root_path
    html.at_css("[data-test='decision-code']")&.text
  end

  describe "POST skip" do
    it "puts the decision aside and shows the next one" do
      oldest = review_ticket(waiting_since: 5.days.ago)
      newer = review_ticket(waiting_since: 2.days.ago)
      sign_in(owner)

      post member_home_card_skip_path, params: { item: "review:#{oldest.id}" }

      expect(response).to redirect_to(root_path)
      expect(shown_code).to eq(newer.code)
    end

    it "decides nothing and writes nothing" do
      ticket = review_ticket
      sign_in(owner)

      expect { post member_home_card_skip_path, params: { item: "review:#{ticket.id}" } }
        .to not_change(Home::Deferral, :count).and(not_change { ticket.reload.status_id })
    end

    it "refuses a decision that is not mine, without saying that it exists" do
      ticket = foreign_ticket
      sign_in(owner)

      post member_home_card_skip_path, params: { item: "review:#{ticket.id}" }

      expect(response).to have_http_status(:not_found)
    end

    it "refuses a made-up key and one of a retired kind" do
      sign_in(owner)

      post member_home_card_skip_path, params: { item: "review:#{SecureRandom.uuid}" }
      expect(response).to have_http_status(:not_found)

      post member_home_card_skip_path, params: { item: "agent_plan:#{SecureRandom.uuid}" }
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST defer" do
    it "puts it off until tomorrow and writes it down, so it holds elsewhere too" do
      ticket = review_ticket
      sign_in(owner)

      expect { post member_home_card_defer_path, params: { item: "review:#{ticket.id}" } }
        .to change(Home::Deferral, :count).by(1).and(not_change { ticket.reload.status_id })

      expect(response).to redirect_to(root_path)
      expect(Home::Deferral.sole.card_key).to eq("review:#{ticket.id}")
    end

    it "takes it off the home, where the count of the put-off ones remembers it" do
      ticket = review_ticket
      sign_in(owner)

      post member_home_card_defer_path, params: { item: "review:#{ticket.id}" }
      get root_path

      expect(html.at_css("[data-test='decision-subject']")).to be_nil
      expect(html.at_css("[data-test='home-count-deferred']").text).to include("1")
    end

    it "refuses a decision that is not mine, without writing anything" do
      ticket = foreign_ticket
      sign_in(owner)

      expect { post member_home_card_defer_path, params: { item: "review:#{ticket.id}" } }
        .not_to change(Home::Deferral, :count)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST back" do
    it "brings back the last one put aside" do
      oldest = review_ticket(waiting_since: 5.days.ago)
      review_ticket(waiting_since: 2.days.ago)
      sign_in(owner)
      post member_home_card_skip_path, params: { item: "review:#{oldest.id}" }

      post member_home_card_back_path

      expect(response).to redirect_to(root_path)
      expect(shown_code).to eq(oldest.code)
    end

    it "says there is nothing to bring back, instead of doing nothing in silence" do
      review_ticket
      sign_in(owner)

      post member_home_card_back_path

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to be_present
    end
  end
end
