# frozen_string_literal: true

require "rails_helper"

# Who may work a ticket, read and changed from a terminal (CYRA-184). Only the choice of a person counts:
# what the old automatic check wrote reads as no choice, and a ticket without a choice is allowed. CYRA-1512
RSpec.describe "Cli::V1::Tickets — eleggibilità agenti", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:, key: "DRFL") }
  let(:owner) do
    create(:account).tap { |account| create(:membership, account:, organization:, role: :owner) }
  end
  let(:token) { Accounts::ApiTokens::Issue.call(account: owner, organization:, name: "cli").value }
  let(:headers) { { "Authorization" => "Bearer #{token.fetch(:secret)}" } }
  let(:ticket) { create(:ticket, :agent_blocked, organization:, project:) }

  let(:machine_blocked) do
    create(:ticket, organization:, project:, agent_eligibility: :blocked, agent_eligibility_source: :automatic,
                    agent_eligibility_reason: "Too vague for an agent.", agent_eligibility_decided_at: Time.current)
  end
  let(:never_assessed) { create(:ticket, organization:, project:) }

  describe "lettura" do
    def shown(ticket)
      get "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", headers: headers

      expect(response).to have_http_status(:ok)
      response.parsed_body.fetch("data").select { |key, _| key.start_with?("agent_eligibility") }
    end

    it "shows the block of a person, with the reason and the time" do
      expect(shown(ticket)).to eq("agent_eligibility" => "blocked", "agent_eligibility_source" => "human",
                                  "agent_eligibility_reason" => ticket.agent_eligibility_reason,
                                  "agent_eligibility_decided_at" => ticket.agent_eligibility_decided_at.as_json)
    end

    it "shows the go-ahead of a person as allowed" do
      expect(shown(create(:ticket, :agent_workable, organization:, project:)))
        .to include("agent_eligibility" => "allowed", "agent_eligibility_source" => "human")
    end

    it "shows a ticket the old automatic check had blocked as allowed, without that reason" do
      expect(shown(machine_blocked)).to eq("agent_eligibility" => "allowed", "agent_eligibility_source" => "automatic",
                                           "agent_eligibility_reason" => nil, "agent_eligibility_decided_at" => nil)
    end

    # The local autopilot files a "pending" ticket as still to decide: with that word it finds nothing to work on.
    it "shows a ticket nobody ever assessed as allowed, never as pending" do
      expect(shown(never_assessed)).to eq("agent_eligibility" => "allowed", "agent_eligibility_source" => "automatic",
                                          "agent_eligibility_reason" => nil, "agent_eligibility_decided_at" => nil)
    end
  end

  describe "filter of the list" do
    let(:person_allowed) { create(:ticket, :agent_workable, organization:, project:) }

    before { [ ticket, person_allowed, machine_blocked, never_assessed ] }

    def listed(value)
      get "/cli/v1/projects/#{project.id}/tickets", params: { agent_eligibility: value }, headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("meta", "total")).to eq(response.parsed_body["data"].size)
      response.parsed_body["data"].map { |row| row["id"] }
    end

    it "blocked finds only what a person kept for people" do
      expect(listed("blocked")).to contain_exactly(ticket.id)
    end

    it "allowed finds every other ticket" do
      expect(listed("allowed")).to contain_exactly(person_allowed.id, machine_blocked.id, never_assessed.id)
    end

    it "pending finds nothing, because nothing waits for an assessment any more" do
      expect(listed("pending")).to be_empty
    end

    it "an unknown value finds nothing instead of everything" do
      expect(listed("anything")).to be_empty
    end

    it "more values together find what each one finds" do
      expect(listed(%w[blocked allowed]).size).to eq(4)
    end
  end

  describe "override" do
    it "consente un ticket bloccato e lo restituisce aggiornato" do
      put "/cli/v1/projects/#{project.id}/tickets/#{ticket.code}/eligibility",
          params: { eligibility: "allowed", reason: "Verificato a mano." }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("data", "agent_eligibility")).to eq("allowed")
      expect(ticket.reload).to have_attributes(agent_eligibility: "allowed", agent_eligibility_source: "human")
    end

    it "keeps a ticket for people and gives back the reason" do
      put "/cli/v1/projects/#{project.id}/tickets/#{never_assessed.code}/eligibility",
          params: { eligibility: "blocked", reason: "Touches production data." }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]).to include("agent_eligibility" => "blocked", "agent_eligibility_source" => "human",
                                                      "agent_eligibility_reason" => "Touches production data.")
      expect(never_assessed.reload).to be_people_only
    end

    it "auto takes the mark away: the ticket is allowed again and nobody assesses it" do
      expect do
        put "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}/eligibility",
            params: { eligibility: "auto" }, headers: headers, as: :json
      end.not_to have_enqueued_job

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]).to include("agent_eligibility" => "allowed", "agent_eligibility_source" => "automatic",
                                                      "agent_eligibility_reason" => nil)
      expect(ticket.reload).not_to be_people_only
    end

    it "rifiuta un valore non previsto" do
      put "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}/eligibility",
          params: { eligibility: "forse" }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "code")).to eq("R422-TICKET-014")
    end

    it "nega a chi non può modificare il ticket" do
      member = create(:account).tap { |a| create(:membership, account: a, organization:, role: :member) }
      create(:project_membership, account: member, project:)
      member_token = Accounts::ApiTokens::Issue.call(account: member, organization:, name: "cli").value

      put "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}/eligibility",
          params: { eligibility: "allowed" },
          headers: { "Authorization" => "Bearer #{member_token.fetch(:secret)}" }, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(ticket.reload.agent_eligibility).to eq("blocked")
    end
  end
end
