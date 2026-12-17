# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Cli::V1::Agents conversations", type: :request do
  let(:account) { create(:account) }
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:secret) { Accounts::ApiTokens::Issue.call(account:, organization:, name: "CLI").value[:secret] }
  let(:headers) { { "Authorization" => "Bearer #{secret}" } }

  def conversation(project, text)
    ticket = create(:ticket, organization:, project:, with_agent_workflow: true)
    attempt = create(:agent_attempt, workflow: ticket.agent_workflow, organization:)
    Agents::AttemptConversation.create!(attempt:, messages: [ { role: "tool", text: } ])
  end

  context "member with agents.view on one project" do
    before do
      create(:membership, account:, organization:, role: :member)
      create(:account_permission, account:, organization:, permission_key: "agents.view", effect: :allow)
      create(:project_membership, project:, account:)
    end

    it "returns the matching attempts of visible projects with ticket, date and the message found" do
      found = conversation(project, "raised LeaseExpired")
      conversation(create(:project, organization:), "LeaseExpired hidden")

      get "/cli/v1/agents/conversations", params: { q: "LeaseExpired" }, headers: headers

      expect(response).to have_http_status(:ok)
      data = response.parsed_body["data"]
      ticket = found.attempt.workflow.ticket
      expect(data.size).to eq(1)
      expect(data.first).to include("attempt_id" => found.attempt_id, "ticket" => ticket.code, "message_index" => 0,
                                    "snippet" => "raised LeaseExpired")
      expect(data.first["started_at"]).to be_present
      expect(data.first["path"]).to include("conversation=#{found.attempt_id}", "#conversation-message-0")
    end

    # CYCL-83 — `cyi agents attempts resume` downloads one conversation to reopen it in Claude on the ticket branch.
    it "returns one saved conversation with its ticket and branch" do
      found = conversation(project, "raised LeaseExpired")
      ticket = found.attempt.workflow.ticket

      get "/cli/v1/agents/conversations/#{found.attempt_id}", headers: headers

      expect(response).to have_http_status(:ok)
      data = response.parsed_body["data"]
      expect(data).to include("attempt_id" => found.attempt_id, "ticket" => ticket.code, "ticket_title" => ticket.title,
                              "branch" => "ticket/#{ticket.code}", "runtime" => found.attempt.runtime,
                              "truncated" => false, "messages" => [ { "role" => "tool", "text" => "raised LeaseExpired" } ])
    end

    it "does not return the conversation of a ticket outside the visible projects" do
      hidden = conversation(create(:project, organization:), "LeaseExpired hidden")

      get "/cli/v1/agents/conversations/#{hidden.attempt_id}", headers: headers

      expect(response).to have_http_status(:not_found)
    end

    it "does not return a conversation past the retention period" do
      old = conversation(project, "raised LeaseExpired")
      old.update_columns(created_at: (Agents::AttemptConversation::RETENTION + 1.day).ago)

      get "/cli/v1/agents/conversations/#{old.attempt_id}", headers: headers

      expect(response).to have_http_status(:not_found)
    end
  end

  it "refuses customers" do
    create(:membership, account:, organization:, role: :customer)
    create(:account_permission, account:, organization:, permission_key: "agents.view", effect: :allow)

    get "/cli/v1/agents/conversations", params: { q: "LeaseExpired" }, headers: headers

    expect(response).to have_http_status(:forbidden)
  end
end
