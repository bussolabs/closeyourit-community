# frozen_string_literal: true

module Api
  module V1
    module Agents
      # Mutazione dedicata della coda host-scoped (CYAU-84): appiattita, senza agent_id nell'URL. Il ticket e
      # la fase non arrivano dal client, ma dalla selezione server-side firmata host-bound. POST /leases resta
      # il contratto legacy indipendente.
      class TicketQueueClaimsController < Api::V1::Leases::BaseController
        def create
          payload = claim_params
          result = ::Agents::TicketQueues::Claim.call(
            organization: Current.organization,
            host: Current.agent_host,
            selection_token: payload.delete(:selection_token),
            params: payload
          )
          return render_lease_error(result.error) if result.err?

          outcome = result.value
          data = AgentLeaseSerializer.new(outcome.lease).as_json.merge(
            "conversation_enabled" => true,
            "attempt_id" => outcome.attempt.id, "review_mode" => outcome.attempt.review_mode, "reviewer" => outcome.attempt.reviewer, "reviewer_model" => outcome.attempt.reviewer_model,
            "work_engine" => outcome.attempt.runtime,
            # CYRA-1133: the model the council chose; missing = the model the automator pins.
            "work_model" => outcome.attempt.work_model,
            # CYAU-329: this machine tries the plan's browser proofs on staging before the production tag.
            "browser_proof" => ::Agents::Workflows::BrowserProof.machine_runs?(outcome.attempt),
            # The machine runs the release script itself; it falls back to a session when the script does not succeed.
            "scripted_release" => outcome.attempt.workflow.ticket.project.scripted_release?,
            # CYAU-329: the project's choice for the Tester. Off: the machine skips it. Dry run: it runs and never sends work back.
            "tester" => outcome.attempt.workflow.ticket.project.tester_mode
          )
          render json: { data: }, status: outcome.fresh_acquisition ? :created : :ok
        end

        private

        def claim_params
          ActionController::Parameters.new(request.request_parameters)
                                      .permit(:selection_token, :host_id, :run_id, :ttl_seconds)
                                      .to_h.symbolize_keys
        end
      end
    end
  end
end
