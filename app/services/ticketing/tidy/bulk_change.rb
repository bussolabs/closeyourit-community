# frozen_string_literal: true

module Ticketing
  module Tidy
    # Closes, sets aside or moves the selected tickets through ChangeStatus/ChangeMilestone, so every guard
    # of the single change holds; no shared transaction, one failure does not undo the others. Each changed
    # ticket is written to a BulkAction as it was before. `tickets` is the visible scope (outside = skipped);
    # `allowed` answers the permission for one ticket. CYRA-1149
    class BulkChange < ApplicationService
      DONE_CATEGORY = ::Types::TicketStatus.categories.fetch("done")
      # Status code each closing kind looks for first; without it, the first or last «done» status.
      STATUS_CODES = { "close" => "resolved", "set_aside" => "closed", "duplicate" => "closed" }.freeze
      KINDS = (STATUS_CODES.keys + [ "move" ]).freeze

      Failure = Data.define(:code, :message)
      # `changed` tickets are in `action`; `skipped` were not visible or already as asked.
      Outcome = Data.define(:action, :changed, :skipped, :failures) do
        def failed = failures.size
      end

      def initialize(organization:, actor:, tickets:, ticket_ids:, kind:, allowed:, milestone_id: nil, true_actor: nil)
        @organization = organization
        @actor = actor
        @true_actor = true_actor
        @tickets = tickets.where(project_id: ::Projects::Project.where(organization_id: organization.id).select(:id))
        @ids = Array(ticket_ids).map { |id| id.to_s.strip }.reject(&:blank?).uniq
        @kind = kind.to_s
        @allowed = allowed
        @milestone_id = milestone_id.presence
      end

      def call
        return error("invalid_kind", "R422-TICKET-026") unless KINDS.include?(@kind)
        return error("no_selection", "R422-TICKET-036") if @ids.empty?
        return error("too_many", "R422-TICKET-025", max: Constants::TIDY_GROUP_LIMIT) if @ids.size > Constants::TIDY_GROUP_LIMIT

        status = target_status unless @kind == "move"
        return error("no_target_status", "R422-TICKET-027") if @kind != "move" && status.nil?

        entries = []
        skipped = 0
        failures = []
        @ids.each do |id|
          outcome = safe_apply(id, status)
          case outcome
          when Failure then failures << outcome
          when Hash then entries << outcome
          else skipped += 1
          end
        end
        action = BulkAction.create!(organization: @organization, actor: @actor, kind: @kind, entries:) if entries.any?
        Result.ok(Outcome.new(action:, changed: entries.size, skipped:, failures:))
      end

      private

      # One ticket at a time, read alone: a domain service that raises counts as that ticket failing,
      # never as the end of the request — the tickets already changed stay changed. CYRA-289
      def safe_apply(id, status)
        ticket = nil
        ApplicationRecord.transaction(requires_new: true) do
          ticket = @tickets.lock.find_by(id:)
          next :skipped if ticket.nil?
          next Failure.new(code: ticket.code, message: I18n.t("member.tickets.tidy.errors.forbidden")) unless @allowed.call(ticket)

          before = { status_id: ticket.status_id, milestone_id: ticket.milestone_id }
          result = status ? change_status(ticket, status) : change_milestone(ticket)
          next Failure.new(code: ticket.code, message: result.error.message) if result.err?
          next :skipped if before == { status_id: ticket.status_id, milestone_id: ticket.milestone_id }

          { "ticket_id" => ticket.id, "code" => ticket.code,
            "from_status_id" => before[:status_id], "to_status_id" => ticket.status_id,
            "from_milestone_id" => before[:milestone_id], "to_milestone_id" => ticket.milestone_id }
        end
      rescue StandardError => e
        Rails.logger.warn("Tidy::BulkChange: #{id} not changed — #{e.class}")
        Failure.new(code: ticket&.code || id, message: I18n.t("member.tickets.tidy.errors.ticket_failed"))
      end

      def change_status(ticket, status)
        ChangeStatus.call(organization: @organization, ticket:, status_id: status.id, channel: :web,
                          actor: @actor, true_actor: @true_actor)
      end

      def change_milestone(ticket)
        ChangeMilestone.call(organization: @organization, ticket:, milestone_id: @milestone_id,
                             actor: @actor, true_actor: @true_actor)
      end

      def target_status
        statuses = @organization.ticket_statuses.where(category: DONE_CATEGORY).order(:position, :created_at).to_a
        code = STATUS_CODES.fetch(@kind)
        statuses.find { |status| status.code == code } || (@kind == "close" ? statuses.first : statuses.last)
      end

      def error(key, code, **options)
        Result.err(AppError.new(I18n.t("member.tickets.tidy.errors.#{key}", **options), code:))
      end
    end
  end
end
