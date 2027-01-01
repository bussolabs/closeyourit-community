# frozen_string_literal: true

require "rails_helper"

# CYRA-591 — one request on a page of its own, with room for the whole text it is decided on.
RSpec.describe "Member::Home::Approvals#show", type: :request do
  let(:org) { create(:organization) }
  let(:owner) { create(:account) }
  let(:project) { create(:project, organization: org) }
  let(:in_review) { create(:ticket_status, :in_review, organization: org) }

  before { create(:membership, account: owner, organization: org, role: :owner) }

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def review_ticket(**attributes)
    create(:ticket, organization: org, project:, status: in_review, reviewer: owner, **attributes)
  end

  def show(kind, id) = get(member_home_approvals_item_path(kind:, id:))

  def page = Nokogiri::HTML(response.body)

  describe "a page of its own" do
    it "opens the request alone, not inside the queue" do
      ticket = review_ticket(title: "Delivered work")
      sign_in(owner)

      show("review", ticket.id)

      expect(response).to have_http_status(:ok)
      expect(page.at_css("[data-test='approval-show']").text).to include(ticket.code, "Delivered work")
      expect(page.at_css("[data-test='approvals-board']")).to be_nil
    end

    it "names the project by its name and its key, not the key alone" do
      project.update!(name: "Shop rails")
      ticket = review_ticket
      sign_in(owner)

      show("review", ticket.id)

      expect(response.body).to include("Shop rails · #{project.key}")
    end

    # Anti-BOLA: "of another organization", "already decided" and "made up" answer alike, or comparing them would
    # tell what exists elsewhere. The id in the address differs by nature, so the path is what is compared.
    it "answers the same for somebody else's request and for one that is gone" do
      other_org = create(:organization)
      stranger = create(:membership, organization: other_org).account
      foreign = create(:ticket, organization: other_org, status: create(:ticket_status, :in_review, organization: other_org),
                                reviewer: stranger)
      sign_in(owner)

      show("review", foreign.id)
      somebody_else = [ response.status, URI.parse(response.location.to_s).path ]
      show("review", SecureRandom.uuid)
      gone = [ response.status, URI.parse(response.location.to_s).path ]

      expect([ somebody_else, gone ]).to all(eq([ 302, member_home_approvals_path ]))
    end

    it "is a 404 for a made-up kind" do
      sign_in(owner)

      show("made_up", SecureRandom.uuid)

      expect(response).to have_http_status(:not_found)
    end

    # The phone app and old messages still open these. CYRA-1512
    %w[agent_plan clarification].each do |retired|
      it "leads the link to a card of the retired kind #{retired} back to the queue, which says it is gone" do
        ticket = review_ticket
        sign_in(owner)

        show(retired, SecureRandom.uuid)
        expect(response).to redirect_to(a_string_starting_with(member_home_approvals_url))

        follow_redirect!
        expect(response).to have_http_status(:ok)
        expect(page.at_css("[data-test='approvals-settled']").text).to include(I18n.t("member.approvals.settled.gone"))
        expect(page.css("[data-test='approvals-board-row']").text).to include(ticket.code)
      end
    end
  end

  describe "the decisions" do
    it "reads the report of the delivered work and offers approve, reject and ask" do
      ticket = review_ticket(title: "Delivered work")
      create(:ticket_report, ticket:, organization: org, body: "The sending queue was rewritten.")
      sign_in(owner)

      show("review", ticket.id)

      expect(page.at_css("[data-test='approvals-detail-report']").text).to include("The sending queue was rewritten.")
      %w[approvals-approve approvals-reject approvals-ask].each do |button|
        expect(page.at_css("[data-test='#{button}']")).to be_present
      end
    end

    # CYRA-389 — the reason of a rejection is kept in the report: the field says that limit, not the one of a message.
    it "says how long the reason of a rejection can be" do
      ticket = review_ticket
      sign_in(owner)

      show("review", ticket.id)

      counter = page.at_css("[data-test='approvals-reject-reason']").ancestors("[data-controller='char-counter']").first
      expect(counter["data-char-counter-max-value"]).to eq(Ticketing::Constants::REVIEW_REASON_MAX_CHARS.to_s)
    end
  end

  # The page has more room than the queue, so it may never show less.
  describe "the text to decide on" do
    it "has the description, the analysis and the acceptance items of a review" do
      ticket = review_ticket(description: "DESCRIPTION-PROBE", technical_analysis: "ANALYSIS-PROBE")
      condition = create(:ticketing_condition, ticket:, text: "CONDITION-PROBE")
      create(:ticketing_scenario, ticket:, title: "SCENARIO-PROBE")
      sign_in(owner)

      show("review", ticket.id)

      expect(response.body).to include("DESCRIPTION-PROBE", "ANALYSIS-PROBE")
      items = page.css("[data-test='review-acceptance-item']").map { |item| item.text.strip }
      expect(items).to contain_exactly("CONDITION-PROBE", "SCENARIO-PROBE")
      expect(items.join).not_to include(condition.code)
    end

    it "says which variable a secret change touches, where, before approving it" do
      environment = create(:environment, organization: org, label: "Production")
      request = create(:secret_change_request, organization: org, project:, environment:, name: "PROBE_VARIABLE",
                                               requested_by: create(:account))
      sign_in(owner)

      show("secret_change", request.id)

      expect(response.body).to include("PROBE_VARIABLE", "Production")
    end
  end

  # Two steps, both checked: with either link broken nobody would reach this page.
  describe "the way in" do
    it "goes from the row of the board to the open request, and from there to the full page" do
      ticket = review_ticket
      sign_in(owner)

      get member_home_approvals_path
      open_request = page.at_css("[data-test='approvals-board-decide']")["href"]
      expect(open_request).to eq(member_home_approvals_path(item: "review:#{ticket.id}"))

      get open_request
      expect(page.at_css("[data-test='approvals-open-full']")["href"])
        .to eq(member_home_approvals_item_path(kind: "review", id: ticket.id))
    end
  end

  # The Italian date formats are written by hand: a missing one raises, and the page answers 500.
  it "opens in Italian too, dates included" do
    owner.update!(locale: "it")
    ticket = review_ticket
    create(:ticket_report, ticket:, organization: org, body: "Done.")
    sign_in(owner)

    show("review", ticket.id)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Torna alle approvazioni")
    expect(response.body).not_to include("translation_missing")
  end
end
