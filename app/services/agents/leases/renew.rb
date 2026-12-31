# frozen_string_literal: true

module Agents
  module Leases
    class Renew < Operation
      def call
        validation = prepare(require_ttl: true, require_scope: true)
        return validation if validation

        Agents::Lease.transaction do
          next forbidden_host unless lock_active_holder
          next ticket_not_found unless lock_ticket

          lease = Agents::Lease.lock.find_by(ticket: @ticket)
          next not_found unless lease

          now = Agents::Leases::Clock.current
          unless lease.active_at?(now)
            retire(lease, released_at: now)
            next not_found
          end
          next conflict(lease) unless owned?(lease)
          next phase_conflict(lease) if phase_mismatch?(lease)
          next profile_drift(lease) if profile_drifted?(lease)
          # CYRA-1134 — before the fixed-deadline branch: a stop answers on every lease, that one included.
          next finish_stop(lease, now) if lease.stop_requested? || lease.pause_expired_at?(now)
          next Coworkers::Assignments::Route.conflict unless routed_to_holder?
          if lease.authoritative_ttl_seconds
            next authoritative_ttl_mismatch(lease) if lease.authoritative_ttl_seconds != @params[:ttl_seconds]

            # Il claim queue ha già fissato la deadline della reservation. Un renew compatibile è
            # idempotente: spostare expires_at riaprirebbe max_parallel oltre quella deadline.
            next Result.ok(lease)
          end

          lease.update!(expires_at: now + renew_ttl_seconds(lease).seconds)
          Result.ok(lease)
        end
      rescue ActiveRecord::RecordInvalid => e
        record_invalid(e)
      rescue ActiveRecord::ValueTooLong, RangeError
        invalid(:lease)
      end

      private

      def owned?(lease) = lease.held_by?(@holder) && lease.run_id == @params[:run_id]

      # CYRA-1134 — the machine reads `command: stop` in this answer; the ticket is free and the step it
      # was running closes as cancelled. A pause past its limit is stopped here, by the system.
      def finish_stop(lease, now)
        unless lease.stop_requested?
          Agents::Leases::StopWork.call(lease:, actor: nil)
          lease.stop_requested_at = now
        end
        Agents::Attempt.status_running
                       .where(workflow_id: lease.ticket.agent_workflow&.id, external_run_id: lease.run_id)
                       .update_all(status: Agents::Attempt.statuses.fetch("cancelled"), finished_at: now, updated_at: now)
        retire(lease, released_at: now)
        Result.ok(lease)
      end

      # Host-first: il renew estende alla scadenza della fase pinnata (tetto server-side), non al TTL del
      # client — che per un lease host-first è solo un'assertion. I lease legacy usano il TTL del client.
      def renew_ttl_seconds(lease)
        return @params[:ttl_seconds] if lease.execution_phase.blank?

        Agents::PhaseProfile.for(lease.execution_phase)&.ttl || @params[:ttl_seconds]
      end
    end
  end
end
