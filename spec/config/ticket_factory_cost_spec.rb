# frozen_string_literal: true

require "rails_helper"

# CYRA-855 — il ticket finto di serie non conia più un mondo intero a ogni chiamata.
#
# The factory used to create an organization, a project, a status, a priority and an author every time: 22 queries
# a ticket instead of the 9 that are enough reusing what the example already has. The reuse cannot be seen by
# reading the factory, and a careless change loses it: these examples hold it.
RSpec.describe "Costo della factory :ticket" do
  # Un'organizzazione già arredata: la condizione normale di una prova che crea più di un ticket.
  let!(:organization) { create(:organization) }
  let!(:project) { create(:project, organization:) }
  let!(:status) { create(:ticket_status, organization:) }
  let!(:priority) { create(:ticket_priority, organization:) }
  let!(:member) do
    create(:account).tap { |account| create(:membership, account:, organization:, role: :member) }
  end

  def counters
    {
      organizations: Organizations::Organization.count,
      projects: Projects::Project.count,
      statuses: Types::TicketStatus.count,
      priorities: Types::TicketPriority.count,
      accounts: Accounts::Account.count,
      memberships: Connections::Membership.count
    }
  end

  it "non crea nessun dato di contorno quando l'organizzazione ne ha già" do
    before_counters = counters

    create(:ticket, organization:)

    expect(counters).to eq(before_counters)
  end

  it "aggancia il ticket al progetto, allo stato, alla priorità e all'autore già presenti" do
    ticket = create(:ticket, organization:)

    expect(ticket).to have_attributes(project:, status:, priority:, reporter: member)
  end

  it "riusa anche l'organizzazione quando la prova non ne indica una" do
    before_counters = counters

    ticket = create(:ticket)

    expect(ticket.project.organization).to eq(organization)
    expect(counters).to eq(before_counters)
  end

  it "resta sotto la metà delle ventidue query di prima" do
    create(:ticket, organization:) # riscaldamento: la prima create carica classi e statement cache

    queries = captured_queries { create(:ticket, organization:) }

    expect(queries.size).to be <= 11
  end

  # Uno stato concluso preso per sbaglio farebbe nascere "risolti" i ticket di serie: il riuso
  # guarda solo gli stati di apertura e, se non ce ne sono, ne conia uno.
  it "non riusa uno stato di chiusura" do
    Types::TicketStatus.destroy_all
    done = create(:ticket_status, :done, organization:)

    ticket = create(:ticket, organization:)

    expect(ticket.status).not_to eq(done)
    expect(ticket.status).to be_category_open
  end
end
