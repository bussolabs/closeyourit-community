# frozen_string_literal: true

# Ticket per la CLI. `code` = identificatore umano (key progetto + numero). status/priority come label.
# Espone il corpo COMPLETO (description + N scenari BDD + N condizioni DoD + analisi tecnica) e i
# riferimenti umani (assignee/reporter/reviewer per nome, milestone/platforms per label): la CLI è il
# canale d'analisi dei ticket e deve vedere tutto ciò che vede la show web — mai meno.
class TicketSerializer < ApplicationSerializer
  attributes :id, :title, :project_id, :description, :technical_analysis, :weight, :votes_count,
             :due_at, :created_at, :updated_at

  attribute(:code) { |ticket| ticket.code }
  attribute(:kind) { |ticket| ticket.kind }
  # Who may work it (CYRA-184): "blocked" when a person kept it for people, with the reason, else "allowed".
  # What the old automatic check wrote counts for nothing, and "pending" is never said: local scripts file
  # such a ticket as still to decide. CYRA-1512
  attribute(:agent_eligibility) { |ticket| ticket.people_only? ? "blocked" : "allowed" }
  attribute(:agent_eligibility_reason) { |ticket| ticket.agent_eligibility_reason if ticket.agent_eligibility_source_human? }
  attribute(:agent_eligibility_source) { |ticket| ticket.agent_eligibility_source }
  attribute(:agent_eligibility_decided_at) { |ticket| ticket.agent_eligibility_decided_at if ticket.agent_eligibility_source_human? }
  attribute(:status) { |ticket| ticket.status&.label }
  attribute(:priority) { |ticket| ticket.priority&.label }
  # Colore del badge (nome famiglia Tailwind, es. amber/emerald/orange) — la CLI lo traduce in pallino
  # di stato (🟡🟢🔴). Serve un token stabile perché le label sono personalizzabili dall'org.
  attribute(:status_color) { |ticket| ticket.status&.color }
  attribute(:priority_color) { |ticket| ticket.priority&.color }
  # Status STABILE (id/code/category) OLTRE alla label già esposta come `status`: le label sono
  # personalizzabili dall'org e localizzate → instabili per l'automazione, che si aggancia a code
  # (stringa) o category (enum del workflow). CYRA-83.
  attribute(:status_ref) { |ticket| StatusReference.for(ticket.status) }
  attribute(:assignee) { |ticket| ticket.assignee&.name }
  attribute(:reporter) { |ticket| ticket.reporter&.name }
  attribute(:reviewer) { |ticket| ticket.reviewer&.name }
  attribute(:milestone) { |ticket| ticket.milestone&.label }
  # Epic padre: id (per rimandarlo a un update) + code, che è l'identità leggibile in output.
  attribute(:parent_id) { |ticket| ticket.parent_id }
  attribute(:parent) { |ticket| ticket.parent&.code }
  attribute(:platforms) { |ticket| ticket.platforms.map(&:label) }

  # Prerequisites (CYRA-83): `blocked` = one is still open, `workable` = none is. A snapshot, not a promise.
  # The list passes params[:blocked_ids], one grouped query for the whole page: see StatusReference#blocked?.
  attribute(:blocked) { |ticket| StatusReference.blocked?(ticket, params) }
  attribute(:workable) { |ticket| !StatusReference.blocked?(ticket, params) }

  # CYRA-1417 — when the ticket's history last moved (null without events). List only: the index passes
  # params[:last_activity_ats], one grouped read for the whole page; the detail keeps today's shape.
  attribute :last_activity_at, if: proc { params[:last_activity_ats] } do |ticket|
    params[:last_activity_ats][ticket.id]
  end

  # Scenari e DoD in ordine (has_many :ordered). Chiavi allineate ai flag CLI.
  attribute(:scenarios) do |ticket|
    ticket.scenarios.map do |scenario|
      { title: scenario.title, step_given: scenario.step_given, step_when: scenario.step_when,
        step_then: scenario.step_then, step_expected: scenario.step_expected }
    end
  end
  attribute(:conditions) { |ticket| ticket.conditions.map { |condition| { text: condition.text } } }
  # CYRA-1318 — the one list, with the codes plans and delivery evidence refer to.
  attribute(:acceptance_items) { |ticket| ticket.acceptance_items.map(&:to_payload) }

  # Guidance risolta del progetto del ticket (CYRA-74): references + procedures composte org → gruppo →
  # progetto, ciascuna con la sua origine. Presente SOLO nel dettaglio (show), dove il controller la
  # pre-calcola e la passa via params; in index params è vuoto e l'attributo è omesso, così la lista non
  # paga la risoluzione né cambia forma. Mai copiata nel testo del ticket: il consumer legge quella risolta.
  attribute :guidance, if: proc { params[:guidance] } do |_ticket|
    Guidance::ResolutionSerializer.new(params[:guidance]).serializable_hash
  end

  # Answered questions (CYAU-240): every answer is a decision taken on the ticket. Without them the diff
  # review judged a choice settled by an answer as a choice the implementer took alone.
  # Detail (show) only, like guidance: the index pays no query and keeps its shape. The param is the
  # questions the reader may see (Ticketing::Question.readable_by), never all of them.
  attribute :answered_questions, if: proc { params[:answered_questions] } do |ticket|
    ticket.answered_question_decisions(params[:answered_questions])
  end

  # CYRA-1163 — the cards of the description's links. Detail only, like guidance: the list pays nothing.
  # The image address is ours and checks who opens it; a card without an image has none.
  attribute :link_previews, if: proc { params[:link_previews] } do |ticket|
    routes = Rails.application.routes.url_helpers
    params[:link_previews].map do |preview|
      image = routes.image_cli_v1_project_ticket_link_preview_path(ticket.project_id, ticket.id, preview.id)
      { url: preview.url, title: preview.title, description: preview.description, site_name: preview.site_name,
        image_url: (image if preview.image.attached?) }
    end
  end
end
