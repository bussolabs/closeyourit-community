# frozen_string_literal: true

module Agents
  module Supporters
    # CYRA-1470 — the choices already written about a project, sent with the round because the session that
    # answers has no network: the published Knowledge pages that fit the questions, and what a person already
    # answered on the project's tickets. Only this project: one client's choices never answer for another.
    # An agent's answers stay out, or the supporter would end up quoting itself.
    class WrittenChoices < ApplicationService
      MAX_PAGES = 5
      PAGE_CHARS = 2_000
      MAX_ANSWERS = 20
      ANSWER_CHARS = 500

      def initialize(ticket:, questions:)
        @ticket = ticket
        @questions = questions
      end

      def call = { pages:, past_answers: }

      private

      def project = @ticket.project

      def pages
        scope = ::Knowledge::Page.live.where(organization_id: project.organization_id).for_projects([ project.id ])
        query = [ @ticket.title, *@questions.map(&:body) ].join("\n")
        ::Knowledge::HybridSearch.call(scope:, query:).scope.limit(MAX_PAGES)
                                 .map { |page| { title: page.title, body: page.body.first(PAGE_CHARS) } }
      end

      def past_answers
        Ticketing::Question.joins(:ticket, :resolved_answer).preload(:ticket, :resolved_answer)
                           .where(ticketing_tickets: { project_id: project.id })
                           .merge(Ticketing::Answer.origin_human)
                           .order(answered_at: :desc, id: :desc).limit(MAX_ANSWERS)
                           .map do |question|
          { ticket: question.ticket.code, question: question.body,
            answer: question.resolved_answer.body.first(ANSWER_CHARS) }
        end
      end
    end
  end
end
