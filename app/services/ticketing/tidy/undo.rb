# frozen_string_literal: true

module Ticketing
  module Tidy
    # Puts the tickets of a bulk change back through ChangeStatus/ChangeMilestone: only its author, within
    # TIDY_UNDO_WINDOW, once — the action is claimed before any ticket moves. A ticket someone changed
    # since stays as it is and is named in `changed_since`: undoing it would erase their work. CYRA-1149
    class Undo < ApplicationService
      Outcome = Data.define(:restored, :changed_since, :failures) do
        def failed = failures.size
      end

      def initialize(organization:, action:, actor:, tickets:, allowed:, true_actor: nil, now: Time.current)
        @organization = organization
        @action = action
        @actor = actor
        @true_actor = true_actor
        @tickets = tickets.where(project_id: ::Projects::Project.where(organization_id: organization.id).select(:id))
        @allowed = allowed
        @now = now
      end

      def call
        refusal = refuse
        return refusal if refusal
        return error("already_undone", "R409-TICKET-029", :conflict) unless claim

        restored = 0
        changed_since = []
        failures = []
        @action.entries.each do |entry|
          outcome = safe_restore(entry)
          case outcome
          when :restored then restored += 1
          when :changed then changed_since << entry["code"]
          else failures << outcome
          end
        end
        Result.ok(Outcome.new(restored:, changed_since:, failures:))
      end

      private

      def refuse
        return error("not_author", "R403-TICKET-028", :forbidden) unless @action.authored_by?(@actor)
        return error("already_undone", "R409-TICKET-029", :conflict) if @action.undone?

        error("expired", "R422-TICKET-030", :unprocessable_content, hours: Constants::TIDY_UNDO_WINDOW.in_hours.to_i) if @action.expired?(@now)
      end

      # One conditional write: whoever claims it first undoes it, the second click finds it taken.
      def claim
        BulkAction.where(id: @action.id, undone_at: nil).update_all(undone_at: @now, updated_at: @now) == 1
      end

      # One ticket at a time, read alone; a service that raises counts as that ticket failing. CYRA-289
      def safe_restore(entry)
        ticket = nil
        ApplicationRecord.transaction(requires_new: true) do
          ticket = @tickets.lock.find_by(id: entry["ticket_id"])
          next BulkChange::Failure.new(code: entry["code"], message: I18n.t("member.tickets.tidy.errors.unavailable")) if ticket.nil?
          next :changed if changed_since?(ticket, entry)
          next BulkChange::Failure.new(code: ticket.code, message: I18n.t("member.tickets.tidy.errors.forbidden")) unless @allowed.call(ticket)

          result = restore(ticket, entry)
          result.ok? ? :restored : BulkChange::Failure.new(code: ticket.code, message: result.error.message)
        end
      rescue StandardError => e
        Rails.logger.warn("Tidy::Undo: #{entry['ticket_id']} not restored — #{e.class}")
        BulkChange::Failure.new(code: entry["code"], message: I18n.t("member.tickets.tidy.errors.ticket_failed"))
      end

      def changed_since?(ticket, entry)
        ticket.status_id != entry["to_status_id"] || ticket.milestone_id != entry["to_milestone_id"]
      end

      def restore(ticket, entry)
        if ticket.status_id != entry["from_status_id"]
          result = ChangeStatus.call(organization: @organization, ticket:, status_id: entry["from_status_id"],
                                     channel: :web, actor: @actor, true_actor: @true_actor)
          return result if result.err?
        end
        return Result.ok(ticket) if ticket.milestone_id == entry["from_milestone_id"]

        ChangeMilestone.call(organization: @organization, ticket:, milestone_id: entry["from_milestone_id"],
                             actor: @actor, true_actor: @true_actor)
      end

      def error(key, code, status, **options)
        Result.err(AppError.new(I18n.t("member.tickets.tidy.errors.#{key}", **options), code:, status:))
      end
    end
  end
end
