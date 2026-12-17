# frozen_string_literal: true

module Api
  module V1
    # Ingest delle metriche di performance (query/metodi lenti) a token bearer. Accetta un singolo
    # campione o un array (volume alto). Il :project_id del path deve combaciare col progetto del
    # token (anti-BOLA). Persistenza async via Metrics::IngestJob. Envelope { data: { accepted } }.
    class MetricsController < Api::V1::IngestBaseController
      # The byte cap lives in IngestBaseController (CYRA-112, CYRA-1039); the cap on the NUMBER of
      # samples (R413-METRIC-004) stays in #create: counting the items needs the parse anyway.
      rescue_from ActionDispatch::Http::Parameters::ParseError do
        render_error("R422-METRIC-001", "Malformed metric", status: :unprocessable_content)
      end

      def create
        list = samples
        if list.size > Metrics::Constants::MAX_BATCH
          return render_error("R413-METRIC-004", "Metric batch too large", status: :content_too_large)
        end

        # UN solo job per richiesta (CYRA-43): il batch raggruppa per fingerprint e applica gli
        # aggregati con un update per gruppo, invece di N job/N transazioni per N campioni.
        stamp_delivery_ids(list, key: "sample_id")
        list.each do |item|
          item["sample_id"] = SecureRandom.uuid if item.is_a?(Hash) && item["sample_id"].blank?
        end
        payload = list.map { |item| Metrics::Ingest::Scrub.call(payload: item) }
        Metrics::IngestJob.perform_later(project_id: Current.project.id, payload: payload)
        render json: { data: { accepted: list.size } }, status: :accepted
      end

      private

      def byte_cap
        Metrics::Constants::MAX_BYTES
      end

      def byte_cap_error_code
        "R413-METRIC-006"
      end

      # Body = singolo oggetto JSON o array (Rails wrappa un array top-level in params["_json"]).
      def samples
        body = request.request_parameters
        Array.wrap(body["_json"] || body)
      end
    end
  end
end
