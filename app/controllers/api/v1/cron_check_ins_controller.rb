# frozen_string_literal: true

module Api
  module V1
    # Heartbeat check-in di un job schedulato (token bearer per-progetto). Il monitor nasce al primo
    # check-in (upsert per slug). Body opzionale: status (ok/fail), duration_ms, reason, name,
    # expected_interval_minutes, grace_minutes, environment. Envelope {data}/{error}.
    class CronCheckInsController < Api::V1::BaseController
      # A check-in needs the ingest scope: a read-only token gets 403. CYRA-37
      before_action -> { require_scope!(:ingest) }

      def create
        result = Crons::RecordCheckIn.call(
          project: Current.project, slug: params[:slug],
          status: params[:status], duration_ms: params[:duration_ms], reason: params[:reason],
          name: params[:name],
          expected_interval_minutes: params[:expected_interval_minutes],
          grace_minutes: params[:grace_minutes], environment: params[:environment]
        )
        if result.ok?
          render json: { data: { slug: result.value.slug, status: result.value.status } }, status: :accepted
        else
          render_error(result.error.code, result.error.message, status: result.error.status, details: result.error.details)
        end
      end
    end
  end
end
