# frozen_string_literal: true

require "rails_helper"

# CYRA-244: l'update via CLI (PATCH /tickets/:id) delega stato/responsabile/traguardo ai service
# dedicati, quindi produce le stesse notifiche e auto-iscrizioni del canale web (parità di canale).
# The request carries the whole ticket, as the CLI sends it: a field left out is emptied.
RSpec.describe "Cli::V1::Tickets update (CYRA-244)", type: :request do
  include ActiveJob::TestHelper

  let(:account) { create(:account) }
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let!(:ticket) { create(:ticket, project:, organization:) }
  # Vede il progetto: gli avvisi arrivano solo a chi lo vede (CYRA-1205).
  let(:member) do
    create(:account).tap do |a|
      create(:membership, account: a, organization:, role: :member)
      create(:project_membership, account: a, project:)
    end
  end

  before { create(:membership, account:, organization:, role: :owner) }

  let(:secret) { Accounts::ApiTokens::Issue.call(account:, organization:, name: "CLI").value[:secret] }
  let(:headers) { { "Authorization" => "Bearer #{secret}" } }

  def patch_ticket(changes)
    whole = { title: ticket.title, description: ticket.description, priority_id: ticket.priority_id,
              status_id: ticket.status_id }
    patch "/cli/v1/projects/#{project.id}/tickets/#{ticket.id}", params: whole.merge(changes), headers:
  end

  it "assegnando un membro: il membro inizia a seguire il ticket e riceve la notifica" do
    expect do
      perform_enqueued_jobs(only: Ticketing::NotifyJob) { patch_ticket(assignee_id: member.id) }
    end.to change { ticket.subscriptions.where(account: member).count }.from(0).to(1)

    expect(response).to have_http_status(:ok)
    expect(ticket.reload.assignee).to eq(member)
    expect(Alerting::Notification.where(account: member, event_type: :ticket_assigned)).to exist
  end

  it "moves the ticket to another status and tells the watchers" do
    new_status = create(:ticket_status, organization:)

    expect { patch_ticket(status_id: new_status.id) }.to have_enqueued_job(Ticketing::NotifyJob)

    expect(response).to have_http_status(:ok), response.body
    expect(ticket.reload.status).to eq(new_status)
  end

  # CYRA-788 — il traguardo è l'ULTIMO campo applicato: se viene rifiutato, stato e assegnatario già
  # passati non devono restare salvati, e nessun avviso deve partire.
  it "traguardo rifiutato → stato e assegnatario non risultano salvati e nessun avviso parte" do
    new_status = create(:ticket_status, organization:)
    milestone_altrui = create(:milestone, project: create(:project, organization:))
    rejected = { status_id: new_status.id, assignee_id: member.id, milestone_id: milestone_altrui.id }

    expect { patch_ticket(rejected) }.not_to have_enqueued_job(Ticketing::NotifyJob)

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body.dig("error", "code")).to eq("R422-TICKET-004")
    ticket.reload
    expect(ticket.status).not_to eq(new_status)
    expect(ticket.assignee).to be_nil
    expect(ticket.milestone).to be_nil
    expect(Ticketing::Event.where(ticket: ticket)).not_to exist
  end
end
