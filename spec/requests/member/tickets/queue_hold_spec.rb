# frozen_string_literal: true

require "rails_helper"

# CYRA-1391 — the ticket page says which queue filter holds an allowed ticket the machines are not offered.
RSpec.describe "Member ticket queue hold", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:owner) { create(:account).tap { |account| create(:membership, account:, organization:, role: :owner) } }
  let(:ticket) { create(:ticket, :agent_workable, organization:, project:, with_agent_workflow: true) }

  before { post login_path, params: { email: owner.email, password: "Secret123!" } }

  def hold_box = Nokogiri::HTML(response.body).at_css("[data-test='agent-eligibility-queue-hold']")

  it "says no machine works on the project" do
    get member_ticket_path(ticket)

    expect(hold_box.text.strip).to eq(I18n.t("member.tickets.agent_eligibility.queue_hold.no_machine"))
  end

  # CYRA-1402 — a triage that asked a question says the run waits for the answer, and links the question.
  context "when triage waits for the answer to its question" do
    let!(:repository) { create(:github_repository, project:) }
    let!(:host) do
      service_account = Accounts::Service::Create.call(organization:, name: "Host SA", project_ids: [ project.id ]).value
      create(:agent_host, organization:, service_account:, last_heartbeat_at: Time.current,
                          repositories: [ project.key ], runtimes: [ { "name" => "claude", "present" => true } ])
    end
    let(:workflow) { ticket.agent_workflow }
    let!(:round) do
      pronta_per!(workflow, "triage")
      workflow.update!(triage_started_at: Time.current)
      Agents::Clarifications::Ask.call(workflow:, attempt: create(:agent_attempt, workflow:),
                                       questions: [ "Which way?" ], author: host.service_account).value
    end
    let(:awaiting) { I18n.t("member.tickets.agent_eligibility.queue_hold.awaiting_answer") }

    def question_link = hold_box.at_css("[data-test='agent-eligibility-queue-hold-question']")

    it "links the question's comment on the Discussion tab" do
      get member_ticket_path(ticket)

      expect(hold_box.text).to include(awaiting)
      expect(question_link["href"])
        .to eq(member_ticket_path(ticket, tab: "discussion", anchor: ActionView::RecordIdentifier.dom_id(round.question_comment)))

      get question_link["href"]
      anchor = Nokogiri::HTML(response.body).at_css("##{ActionView::RecordIdentifier.dom_id(round.question_comment)}")
      expect(anchor).to be_present
    end

    it "says the same without a link when the question has no comment" do
      round.question_comment.destroy!

      get member_ticket_path(ticket)

      expect(response).to have_http_status(:ok)
      expect(hold_box.text.strip).to eq(awaiting)
      expect(question_link).to be_nil
    end

    it "drops the message once the question is answered" do
      Agents::Clarifications::Settle.call(clarification: round, author: owner, answers: [ "This way." ])

      get member_ticket_path(ticket)

      expect(response.body).not_to include(awaiting)
    end
  end

  it "shows nothing on a ticket that is not allowed" do
    ticket.update_columns(agent_eligibility: Ticketing::Ticket.agent_eligibilities[:pending])

    get member_ticket_path(ticket)

    expect(hold_box).to be_nil
  end
end
