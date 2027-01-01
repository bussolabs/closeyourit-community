# frozen_string_literal: true

require "rails_helper"

# CYRA-184 — the "only people" switch of the ticket page: a person keeps a ticket for people, or lets agents take it.
RSpec.describe "Member::Tickets::Eligibilities", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:owner) do
    create(:account).tap { |account| create(:membership, account:, organization:, role: :owner) }
  end
  let(:reader) do
    create(:account).tap do |account|
      create(:membership, account:, organization:, role: :member)
      create(:project_membership, account:, project:)
    end
  end
  let(:ticket) { create(:ticket, organization:, project:) }
  let(:kept) do
    create(:ticket, organization:, project:, agent_eligibility: :blocked, agent_eligibility_source: :human,
                    agent_eligibility_reason: "It touches the customer's bank details.",
                    agent_eligibility_decided_by: owner, agent_eligibility_decided_at: Time.zone.local(2026, 11, 16, 21, 2))
  end

  before { sign_in(owner) }

  def sign_in(account)
    post login_path, params: { email: account.email, password: "Secret123!" }
  end

  def text(key, **options) = I18n.t("member.tickets.agent_eligibility.#{key}", **options)

  describe "switching it on" do
    it "keeps the ticket for people, with the reason, and says who decided" do
      patch member_ticket_eligibility_path(ticket), params: { eligibility: "blocked", reason: "It needs a phone call." }

      expect(response).to redirect_to(member_ticket_path(ticket))
      expect(flash[:notice]).to eq(text("updated.blocked"))
      expect(ticket.reload).to be_people_only
      expect(ticket).to have_attributes(agent_eligibility_reason: "It needs a phone call.", agent_eligibility_decided_by: owner)
      expect(ticket.events.where(action: "agent_eligibility_overridden", actor: owner)).to exist
    end

    it "needs no reason, and invents none" do
      patch member_ticket_eligibility_path(ticket), params: { eligibility: "blocked", reason: "  " }

      expect(ticket.reload).to be_people_only
      expect(ticket.agent_eligibility_reason).to be_blank
    end
  end

  it "switching it off opens the ticket to agents again and drops the old reason" do
    patch member_ticket_eligibility_path(kept), params: { eligibility: "allowed", reason: "ignored" }

    expect(flash[:notice]).to eq(text("updated.allowed"))
    expect(kept.reload).not_to be_people_only
    expect(kept.agent_eligibility_reason).to be_blank
  end

  # "auto" was the third choice, while the AI gave its opinion: a page left open may still send it.
  %w[auto maybe].each do |value|
    it "refuses \"#{value}\" without touching the ticket" do
      patch member_ticket_eligibility_path(kept), params: { eligibility: value }

      expect(flash[:alert]).to eq(text("errors.invalid"))
      expect(kept.reload).to be_people_only
    end
  end

  describe "the ticket page" do
    def panel_of(ticket)
      get member_ticket_path(ticket)
      Nokogiri::HTML(response.body).at_css('[data-test="ticket-agent-eligibility-panel"]')
    end

    it "marks a ticket kept for people, with the reason and who decided" do
      panel = panel_of(kept)

      expect(panel.at_css("[data-test='agent-eligibility-badge']").text.strip).to eq(text("blocked"))
      expect(panel.text).to include("It touches the customer's bank details.")
      expect(panel.at_css("[data-test='agent-eligibility-attribution']").text)
        .to include(text("decided_by", name: owner.name, when: I18n.l(kept.agent_eligibility_decided_at, format: :long)))
    end

    it "reads as open to everyone a ticket nobody decided on" do
      panel = panel_of(ticket)

      expect(panel.at_css("[data-test='agent-eligibility-badge']")).to be_nil
      expect(panel.text).to include(text("anyone"))
      expect(panel.at_css("[aria-pressed='true']").text.strip).to eq(text("switch.anyone"))
    end

    # Only a person's choice counts: what the AI wrote before is neither a mark nor a reason.
    it "reads as open to everyone a ticket only the AI had blocked, without its reason" do
      panel = panel_of(create(:ticket, organization:, project:, agent_eligibility: :blocked, agent_eligibility_source: :automatic,
                                       agent_eligibility_reason: "It seems to touch production."))

      expect(panel.at_css("[data-test='agent-eligibility-badge']")).to be_nil
      expect(panel.text).to include(text("anyone"))
      expect(panel.text).not_to include("It seems to touch production.")
    end

    it "offers one two-way switch, never red, that sends only the other side" do
      switch = panel_of(kept).at_css("[data-test='agent-eligibility-switch']")

      expect(switch.at_css("[aria-pressed='true']").text.strip).to eq(text("switch.people"))
      expect(switch.at_css("[data-test='agent-eligibility-allow']")).to be_present
      expect(switch.at_css("[data-test='agent-eligibility-block']")).to be_nil
      expect(switch.to_html).not_to include("red-")
    end

    it "asks for the reason in a dialog that can be confirmed empty, and says what follows" do
      panel = panel_of(ticket)
      dialog = panel.at_css("dialog[data-test='agent-eligibility-block-modal']")

      expect(panel.at_css("[data-test='agent-eligibility-block']")["data-action"]).to eq("ui--dialog#open")
      expect(dialog.at_css("form")["action"]).to eq(member_ticket_eligibility_path(ticket))
      expect(dialog.at_css("textarea[name='reason']")["required"]).to be_nil
      expect(dialog.at_css("button[type='submit'][name='eligibility']")["value"]).to eq("blocked")
      expect(dialog.text).to include(text("block_effect"))
    end

    # The live update knows no viewer: buttons inside its target would vanish from the page of who can use them.
    it "keeps the live update target in the panel, with no button inside" do
      target = panel_of(ticket).at_css("[id='#{ActionView::RecordIdentifier.dom_id(ticket)}_agent_eligibility']")

      expect(target).to be_present
      expect(target.css("button, form, dialog")).to be_empty
    end

    it "shows the state without the switch to who cannot edit the ticket" do
      sign_in(reader)
      panel = panel_of(kept)

      expect(panel.at_css("[data-test='agent-eligibility-badge']")).to be_present
      expect(panel.at_css("[data-test='agent-eligibility-switch']")).to be_nil
    end
  end

  describe "who may switch it" do
    it "refuses who cannot edit the ticket" do
      sign_in(reader)

      patch member_ticket_eligibility_path(kept), params: { eligibility: "allowed" }

      expect(response).to have_http_status(:forbidden).or have_http_status(:found)
      expect(kept.reload).to be_people_only
    end

    it "answers 404 on a ticket the person cannot see" do
      foreign = create(:ticket, organization: create(:organization))

      patch member_ticket_eligibility_path(foreign), params: { eligibility: "blocked" }

      expect(response).to have_http_status(:not_found)
    end
  end

  it "is never changed by the edit form" do
    patch member_ticket_path(kept),
          params: { ticket: { title: kept.title, description: "New body", status_id: kept.status_id,
                              priority_id: kept.priority_id, agent_eligibility: "allowed" } }

    expect(kept.reload).to be_people_only
  end
end
