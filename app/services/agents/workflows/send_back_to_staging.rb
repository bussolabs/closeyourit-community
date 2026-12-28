# frozen_string_literal: true

module Agents
  module Workflows
    # CYRA-1030 — «Rimanda allo staging»: un rilascio fermo in produzione per un difetto nel codice
    # preparato torna alla prova, che preparerà un codice nuovo.
    #
    # «Riprova» (Unblock) riapre solo la produzione, sullo stesso codice sigillato: il guasto si ripete.
    # Annullare butterebbe via triage, piano e codice già approvati. Qui si cancella il tentativo in
    # produzione E la conclusione della prova — data, verifica, numero sigillato, prova del rilascio
    # ancora aperta — così niente di vecchio può far ripartire la produzione sul codice difettoso, e
    # la fila dei rilasci del repository (ProductionLock) si libera. Decide il CTO effettivo.
    class SendBackToStaging < ApplicationService
      include CtoGate
      include ConcludedTicketGate

      # CYRA-1377 — the lists live on Agents::Workflow: the rework of approved work clears the same ones.
      PRODUCTION_CLEARED = Agents::Workflow::PRODUCTION_CLEARED
      STAGING_PROOF_CLEARED = Agents::Workflow::STAGING_PROOF_CLEARED

      # CYRA-1459 — `by_server:` the server redoes a release that failed, without stopping it first.
      def initialize(workflow:, actor:, now: Time.current, client: nil, by_server: false, reason: "sent_back_to_staging")
        @workflow = workflow
        @actor = actor
        @now = now
        @client = client
        @by_server = by_server
        @reason = reason
      end

      def call
        return forbidden unless @by_server || authorized_cto?
        return concluded_ticket if concluded_ticket?
        return not_stopped unless sendable?

        # CYRA-1092 — le versioni del deposito si leggono PRIMA di bloccare la lavorazione: una lettura
        # lenta non deve tenerla ferma per gli altri. Senza, il numero di prova non si sceglie: potrebbe
        # ricadere su una prova fatta a mano, e il rilascio sarebbe respinto.
        @rewind = Agents::Releases::Rewind.new(workflow: @workflow, actor: @actor, now: @now, client: @client,
                                               reason: @reason)
        return tags_unreadable if @rewind.read_tags.nil?

        sent_back = false
        ApplicationRecord.transaction do
          @workflow.lock!
          # Due clic ravvicinati: il secondo trova la lavorazione già in coda per la prova, e non la
          # rimanda indietro una seconda volta.
          return not_stopped unless sendable?

          landed_at = @workflow.closer_staging_verified_at || @now
          @workflow.update!(**Agents::Workflow.cleared_block(@now), **PRODUCTION_CLEARED, **STAGING_PROOF_CLEARED)
          # Lo stesso gesto del rifiuto della revisione (Ticketing::RejectReview): la fase conclusa
          # torna al lavoro. Una prova mai avviata non ha niente da rifare: non si tocca niente.
          raise ActiveRecord::Rollback unless @workflow.send_phase_back_to_work!("closer_staging")

          @workflow.reload
          raise ActiveRecord::Rollback unless @rewind.release_numbers!(landed_at)

          @rewind.close_live_probes!
          sent_back = true
        end
        unless sent_back
          @workflow.reload
          return @rewind.number_taken? ? number_taken : not_stopped
        end

        project_status
        Result.ok(@workflow)
      end

      private

      def sendable?
        return @workflow.stopped_in_production? unless @by_server

        !@workflow.terminal? && !@workflow.blocked_at? && @workflow.closer_production_completed_at?
      end

      # La parola sul ticket torna quella della prova. Dopo il commit, come in Staging::VerifyMerge: un
      # ticket senza destinazione configurata non deve annullare un rimando già deciso.
      def project_status
        outcome = StatusProjection.call(workflow: @workflow, actor: @actor)
        return unless outcome.err?

        Rails.logger.warn("SendBackToStaging: stato non riallineato (workflow=#{@workflow.id}, " \
                          "code=#{outcome.error.code})")
      end

      def not_stopped
        Result.err(AppError.new("La lavorazione non è ferma in produzione",
                                code: "R409-WORKFLOW-017", status: :conflict))
      end

      # Lo stesso errore di Releases::NextVersion: la lavorazione resta ferma e il rimando si riprova.
      def tags_unreadable
        Result.err(AppError.new("Non è stato possibile leggere le versioni già uscite",
                                code: "R409-WORKFLOW-008", status: :conflict, details: { github: @rewind.github_error }))
      end

      def number_taken
        Result.err(AppError.new("Il numero di versione è stato assegnato a un'altra lavorazione",
                                code: "R409-WORKFLOW-009", status: :conflict))
      end
    end
  end
end
