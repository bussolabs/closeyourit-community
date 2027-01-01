# frozen_string_literal: true

require "rails_helper"

# CYRA-261 — agents and the command line write these texts in markdown, and people read them rendered. Checked
# on the real pages, not only on the component: markdown arrives rendered, plain text does not change, and the
# HTML of who writes stays text.
RSpec.describe "Member ticket markdown rendering", type: :request do
  let(:organization) { create(:organization) }
  let(:project) { create(:project, organization:) }
  let(:ticket) { create(:ticket, organization:, project:) }
  let(:cto) { create(:account) }

  before do
    create(:membership, :owner, organization:, account: cto)
    create(:project_membership, project:, account: cto)
    organization.update!(cto:)
    post login_path, params: { email: cto.email, password: "Secret123!" }
  end

  describe "la scheda del ticket" do
    it "rende la descrizione scritta in markdown" do
      ticket.update!(description: "## Contesto\n\n- primo punto\n- secondo punto\n\nCon **enfasi**.")

      get member_ticket_path(ticket)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("<h2>Contesto</h2>")
      expect(response.body).to include("<li>primo punto</li>")
      expect(response.body).to include("<strong>enfasi</strong>")
      expect(response.body).not_to include("## Contesto")
    end

    # Chi scrive senza markdown non deve accorgersi di niente: gli a capo singoli restano a capo.
    it "tiene gli a capo del testo scritto senza formattazione" do
      ticket.update!(description: "prima riga\nseconda riga")

      get member_ticket_path(ticket)

      expect(response.body).to include("prima riga<br>\nseconda riga")
    end

    it "rende gli scenari e le condizioni in linea, senza mandarli a capo sotto l'etichetta" do
      scenario = ticket.scenarios.create!(title: "Caso base", step_given: "un ticket con `codice`",
                                          step_when: "premo **Crea**", step_then: "vedo l'esito", position: 1)
      ticket.conditions.create!(text: "La spec `automation_tab` è verde", position: 1)

      get member_ticket_path(ticket)

      expect(response.body).to include("<code>codice</code>")
      expect(response.body).to include("<strong>Crea</strong>")
      expect(response.body).to include("<code>automation_tab</code>")
      # inline = niente <p> attorno allo step, o la griglia etichetta/valore si spezza.
      expect(response.body).not_to include("<p>premo <strong>Crea</strong></p>")
      expect(scenario.reload.step_when).to eq("premo **Crea**")
    end

    it "lascia l'HTML di chi scrive come testo visibile, mai come markup" do
      ticket.update!(description: "usa <div> per il layout <script>alert(1)</script>")

      get member_ticket_path(ticket)

      expect(response.body).not_to include("<script>alert(1)</script>")
      expect(response.body).to include("&lt;div&gt;")
    end
  end

  describe "i commenti" do
    it "rende il markdown del commento (li scrivono anche gli agenti)" do
      create(:ticket_comment, organization:, ticket:, author: cto,
                              body: "Fatto:\n\n- [x] analisi\n- [ ] rilascio")

      get member_ticket_path(ticket, tab: "discussion")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("<li><input type=\"checkbox\"")
      expect(response.body).not_to include("- [x] analisi")
    end
  end

  describe "the Questions tab" do
    it "renders the markdown of a question and of its answer" do
      asker = create(:account).tap { |account| create(:membership, account:, organization:, role: :member) }
      question = Ticketing::Question.create!(ticket:, author: asker, body: "Vale anche per la **riga di comando**?")
      Ticketing::Questions::Answer.call(question:, author: cto, body: "Sì, **anche** da `cyi tickets update`")

      get member_ticket_path(ticket, tab: "questions")

      expect(response.body).to include("<strong>riga di comando</strong>")
      expect(response.body).to include("<code>cyi tickets update</code>")
      expect(response.body).to include("<strong>anche</strong>")
    end
  end
end
