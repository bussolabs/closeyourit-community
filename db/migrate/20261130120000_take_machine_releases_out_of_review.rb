# frozen_string_literal: true

# CYRA-1375 — In Review now means a person can accept the work for production. Tickets put there by the old
# rule while the machine still releases go back to the work status; each move leaves a history entry,
# which `down` reads back.
class TakeMachineReleasesOutOfReview < ActiveRecord::Migration[8.1]
  MARK = "cyra_1375_rollout"
  GO_AHEAD_KINDS = %w[production_approval held_by_person].freeze
  IN_PROGRESS = 1

  class Status < ActiveRecord::Base
    self.table_name = "types_ticket_statuses"
  end

  class Ticket < ActiveRecord::Base
    self.table_name = "ticketing_tickets"
  end

  class Event < ActiveRecord::Base
    self.table_name = "ticketing_events"
  end

  def up
    releasing_in_review.find_each do |ticket|
      from = Status.find(ticket.status_id)
      target = work_status(from.organization_id)
      next if target.nil?

      Ticket.transaction do
        record(ticket, from, target)
        ticket.update_columns(status_id: target.id, updated_at: Time.current)
      end
    end
  end

  # Back to review only where nothing has moved since.
  def down
    Event.where(action: "status_changed").where("data->>'rollout' = ?", MARK).find_each do |event|
      Ticket.where(id: event.ticket_id, status_id: event.data["to_id"]).update_all(status_id: event.data["from_id"])
      event.destroy!
    end
  end

  # Open releases past the staging check, not waiting for a person, whose ticket sits on a review status.
  def releasing_in_review
    releasing = "SELECT 1 FROM agents_workflows WHERE agents_workflows.ticket_id = ticketing_tickets.id " \
                "AND agents_workflows.cancelled_at IS NULL AND agents_workflows.completed_at IS NULL " \
                "AND agents_workflows.closer_staging_verified_at IS NOT NULL " \
                "AND (agents_workflows.blocked_kind IS NULL OR agents_workflows.blocked_kind NOT IN " \
                "(#{GO_AHEAD_KINDS.map { |kind| connection.quote(kind) }.join(", ")}))"
    Ticket.where(status_id: Status.where(review_gate: true).select(:id)).where("EXISTS (#{releasing})")
  end

  # The last active work status that is not a review, as Agents::Workflows::StatusProjection picks it.
  def work_status(organization_id)
    Status.where(organization_id:, active: true, review_gate: false, category: IN_PROGRESS)
          .order(:position, :label).last
  end

  def record(ticket, from, target)
    now = Time.current
    Event.create!(ticket_id: ticket.id, organization_id: from.organization_id, action: "status_changed",
                  actor_name: "Sistema", created_at: now, updated_at: now,
                  data: { status: { from: from.label, to: target.label }, rollout: MARK,
                          from_id: from.id, to_id: target.id })
  end
end
