# frozen_string_literal: true

module Ticketing
  # CYRA-1136 — sends chosen GitHub review threads back to the autopilot. It reads them again from
  # GitHub (they must still exist and be open), copies their text, then rejects the review in :rework
  # mode: the ticket goes back in progress and the autopilot is queued again with a fresh budget.
  # Who may call it is the controller's gate, the same as the rejection (tickets.edit).
  class SendReviewComments < ApplicationService
    LIMIT = 10

    def initialize(organization:, ticket:, thread_ids:, actor:, true_actor: nil, reader: Ticketing::Github::ReviewThreads)
      @organization = organization
      @ticket = ticket
      @thread_ids = Array(thread_ids).map(&:to_s).compact_blank.uniq
      @actor = actor
      @true_actor = true_actor
      @reader = reader
    end

    def call
      return err("R422-TICKET-035", :unprocessable_content, "none_chosen") if @thread_ids.empty?
      return err("R422-TICKET-035", :unprocessable_content, "too_many", count: LIMIT) if @thread_ids.size > LIMIT

      workflow = @ticket.agent_workflow
      return err("R409-TICKET-031", :conflict, "not_sendable") unless workflow&.review_comments_sendable?

      reading = @reader.call(ticket: @ticket)
      return reading if reading.err?

      chosen = chosen_threads(reading.value.threads)
      return err("R409-GITHUB-017", :conflict, "stale") if chosen.nil?

      selection = chosen.map { |thread| attributes_for(thread) }
      findings = selection.map { |attributes| Agents::ReviewComment.new(attributes).finding }
      if ActiveSupport::JSON.encode(findings).bytesize > 48.kilobytes
        return err("R422-TICKET-035", :unprocessable_content, "too_large")
      end

      pull = reading.value.pull_request
      save_selection = lambda do |locked|
        next false unless locked&.review_comments_sendable?
        next false unless @ticket.github_pull_requests.state_open.order(created_at: :desc).first&.id == pull.id
        next false if locked.review_comments.pending.where.not(thread_id: @thread_ids).exists?

        record!(locked, pull, selection)
        true
      end
      RejectReview.call(organization: @organization, ticket: @ticket, actor: @actor, true_actor: @true_actor,
                        mode: :rework, pending_selection: save_selection,
                        reason: I18n.t("member.tickets.github.review_threads.reason", count: chosen.size))
    end

    private

    # Every chosen id must be an open thread right now, or nothing is sent: a partial send would act on
    # a choice the person did not make.
    def chosen_threads(threads)
      open = threads.index_by { it[:id] }
      chosen = @thread_ids.map { open[it] }
      chosen.all? ? chosen : nil
    end

    def attributes_for(thread)
      text = thread[:body].to_s.first(Agents::ReviewComment::BODY_LIMIT).presence || "-"
      { thread_id: thread[:id], path: thread[:path].presence, line: thread[:line], author_login: thread[:author].presence,
        body: text, url: thread[:url], outdated: thread[:outdated] }
    end

    # Runs inside RejectReview, after the workflow and ticket have both been locked.
    def record!(workflow, pull_request, selection)
      existing = workflow.review_comments.pending.index_by(&:thread_id)
      selection.each do |attributes|
        row = existing[attributes[:thread_id]] || Agents::ReviewComment.new
        row.update!(**attributes, workflow:, received_by: nil, sent_by: @actor,
                    repository_full_name: pull_request.repository.full_name, pull_number: pull_request.number)
      end
    end

    def err(code, status, key, **options)
      Result.err(AppError.new(I18n.t("member.tickets.github.review_threads.errors.#{key}", **options),
                              code:, status:))
    end
  end
end
