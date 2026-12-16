# frozen_string_literal: true

module Agents
  module Releases
    # CYRA-621 — assegna il numero a una lavorazione, una volta sola, prima che il rilascio parta.
    #
    # Idempotente per (lavorazione, fase): un secondo claim sulla stessa fase ritrova la riga e non ne
    # fa un'altra. È quello che tiene insieme la versione di prova e quella definitiva — prima le
    # numeravano due sessioni diverse in due momenti diversi, e niente garantiva che tornassero.
    #
    # La corsa fra due lavorazioni dello stesso progetto la perde il DATABASE, non GitHub a
    # pubblicazione avvenuta: l'indice unico su (repository, versione) rifiuta il doppione, si rilegge
    # da capo e si riprova una volta. Prima leggevano lo stesso «ultimo numero» e sceglievano lo
    # stesso nome, e la seconda pubblicazione veniva respinta senza che nessuno avesse sbagliato.
    class Assign < ApplicationService
      ATTEMPTS = 2

      def initialize(workflow:, execution_phase:, client: nil)
        @workflow = workflow
        @execution_phase = execution_phase
        @client = client
      end

      def call
        return Result.ok(nil) unless Agents::ReleaseAssignment::PHASES.include?(@execution_phase)

        repository = @workflow.ticket.project.github_repository
        return Result.ok(nil) if repository.nil?

        existing = Agents::ReleaseAssignment.find_by(workflow: @workflow, execution_phase: @execution_phase)
        return renew_rejected_beta(existing, repository) if existing && rejected_beta?(existing)
        return Result.ok(existing) if existing && !overtaken?(existing, repository)

        existing&.destroy!

        # Sulla versione definitiva il punto da pubblicare non è negoziabile: è il commit che il
        # sistema ha VISTO atterrare. Senza, non si assegna niente e la fase non parte — pubblicare
        # «da qualche parte» è esattamente ciò che questo lavoro toglie di mezzo.
        sha = @execution_phase == "closer_production" ? verified_commit : nil
        return Result.err(missing_commit) if @execution_phase == "closer_production" && sha.blank?

        assign(repository, sha)
      end

      private

      def client = @client ||= Github::Client.new

      def rejected_beta?(existing)
        @execution_phase == "closer_staging" && @workflow.staging_code_rejection&.result&.dig("tag") == existing.version
      end

      # Read remote tags when the corrected work is claimed, outside the delivery lock.
      def renew_rejected_beta(existing, repository)
        computed = NextVersion.call(repository:, tickets: [ @workflow.ticket ], client:)
        return computed if computed.err?

        existing.with_lock do
          if rejected_beta?(existing)
            base = existing.version.sub(/-beta\.\d+\z/, "")
            data = computed.value
            if data[:tags].include?(base) || (!existing.landed_at? && higher_beta(data, parse(base)))
              base = settled_version(repository, data)
            end
            existing.update!(version: version_number(repository, data.merge(version: base)))
          end
        end
        Result.ok(existing)
      rescue ActiveRecord::RecordNotUnique
        Result.err(AppError.new("Release number already assigned", code: "R409-WORKFLOW-009", status: :conflict))
      end

      def assign(repository, sha)
        attempt_number = 0
        begin
          attempt_number += 1
          computed = Agents::Releases::NextVersion.call(repository:, tickets: [ @workflow.ticket ], client:)
          return computed if computed.err?

          computed = Result.ok(computed.value.merge(version: settled_version(repository, computed.value)))

          Result.ok(Agents::ReleaseAssignment.create!(
                      workflow: @workflow, ticket: @workflow.ticket, github_repository: repository,
                      execution_phase: @execution_phase, version: version_number(repository, computed.value),
                      sha:, baseline_tag: computed.value[:baseline_tag]
                    ))
        rescue ActiveRecord::RecordNotUnique
          # Un'altra lavorazione ha preso quel nome fra il calcolo e la scrittura: si rilegge e si
          # riprova. Una volta sola — se succede due volte non è più una corsa, è qualcosa da guardare.
          retry if attempt_number < ATTEMPTS

          Result.err(AppError.new("Il numero di versione è stato assegnato a un'altra lavorazione",
                                  code: "R409-WORKFLOW-009", status: :conflict))
        end
      end

      # CYRA-878 — production publishes the number its own staging release carried: the CHANGELOG heading
      # on the sealed commit is that number. Staging never reuses a number another workflow of the same
      # repository still holds: two workflows under one heading could not both reach production.
      def settled_version(repository, computed)
        return own_staging_version || computed[:version] if @execution_phase == "closer_production"

        pending = pending_versions(repository, computed[:baseline_tag])
        published = higher_beta(computed, parse(computed[:version]))
        pending << published if published
        return computed[:version] if pending.empty? || (parse(computed[:version]) <=> pending.max) == 1

        major, minor, patch = pending.max
        fixes = parse(computed[:version])[2].positive?
        fixes ? "v#{major}.#{minor}.#{patch + 1}" : "v#{major}.#{minor + 1}.0"
      end

      # CYRA-1064 — a staging number nothing has published yet, which a newer release already reached:
      # its heading is on main and the closer could never use it. Production keeps its own number.
      # CYRA-1030 — a number sent back to staging already has its own heading on main: never overtaken.
      def overtaken?(existing, repository)
        return false unless @execution_phase == "closer_staging" && !@workflow.closer_staging_completed_at?
        return false if existing.landed_at?

        mine = parse(existing.version.sub(/-beta\.\d+\z/, ""))
        return true if released_sibling_versions(repository).any? { |version| (mine <=> version) <= 0 }

        computed = Agents::Releases::NextVersion.call(repository:, tickets: [ @workflow.ticket ], client:)
        return true if computed.ok? && higher_beta(computed.value, mine)

        baseline = computed.ok? && computed.value[:baseline_tag]
        baseline.present? && (mine <=> parse(baseline)) <= 0
      end

      # A manually published beta can be ahead of both the stable tag and the server's
      # reservations. Keep other major versions independent and reuse the counter on ties.
      def higher_beta(computed, mine)
        Array(computed[:tags]).filter_map do |tag|
          match = /\Av(\d+)\.(\d+)\.(\d+)-beta\.\d+\z/.match(tag)
          next unless match

          version = match.captures.map(&:to_i)
          version if version.first == mine.first && (version <=> mine).positive?
        end.max
      end

      # CYRA-1065 — staging numbers other workflows of this repository already merged to main: without a
      # staging channel no tag records them, and only this tells that their heading is already there.
      # CYRA-1030 — a number sent back to staging stays merged while its new staging runs.
      # CYRA-1331 — a number whose run is gone counts as merged: nothing says it is not, and skipping a
      # name is safer than giving out one already published.
      def released_sibling_versions(repository)
        Agents::ReleaseAssignment.for_phase("closer_staging")
                                 .where(github_repository: repository).not_of(@workflow)
                                 .left_joins(:workflow)
                                 .where("agents_release_assignments.workflow_id IS NULL " \
                                        "OR agents_workflows.closer_staging_completed_at IS NOT NULL " \
                                        "OR agents_release_assignments.landed_at IS NOT NULL")
                                 .pluck(:version).map { |version| parse(version.sub(/-beta\.\d+\z/, "")) }
      end

      def own_staging_version
        Agents::ReleaseAssignment.find_by(workflow: @workflow, execution_phase: "closer_staging")
                                 &.version&.sub(/-beta\.\d+\z/, "")
      end

      # Staging numbers of OTHER workflows of this repository that are above the last stable tag, i.e.
      # still waiting for their production release. CYRA-1031 — cancelled workflows count too: their
      # beta tag and CHANGELOG section may already be published, and cancelling takes neither back.
      # CYRA-1331 — nor does destroying the run or the ticket: a number without its run counts too.
      def pending_versions(repository, baseline_tag)
        floor = baseline_tag ? parse(baseline_tag) : [ 0, 0, 0 ]
        Agents::ReleaseAssignment.for_phase("closer_staging")
                                 .where(github_repository: repository).not_of(@workflow)
                                 .pluck(:version)
                                 .map { |version| parse(version.sub(/-beta\.\d+\z/, "")) }
                                 .select { |version| (version <=> floor) == 1 }
      end

      def parse(version) = version.delete_prefix("v").split(".").map(&:to_i)

      # La prova porta il suffisso: è la stessa versione, provata prima di uscire. CYRA-1092 — il
      # contatore parte dalla prova più alta di QUELLA versione fra quelle assegnate in questo
      # repository (un numero promesso può non essere ancora pubblicato) e quelle già nel deposito
      # (anche fatte a mano). Le prove di altri repository non c'entrano.
      def version_number(repository, computed)
        return computed[:version] if @execution_phase == "closer_production"

        assigned = Agents::ReleaseAssignment.for_phase("closer_staging").where(github_repository: repository)
                                            .where("version LIKE ?", "#{computed[:version]}-beta.%").pluck(:version)
                                            .map { |version| version[/-beta\.(\d+)\z/, 1].to_i }
        published = Agents::Releases::NextVersion.highest_beta(computed[:tags], computed[:version])
        "#{computed[:version]}-beta.#{[ assigned.max.to_i, published ].max + 1}"
      end

      # Il commit che il sistema ha visto atterrare sulla linea principale (CYRA-620): non quello che
      # la macchina dichiara, che è la cosa che si sta smettendo di credere sulla parola.
      def verified_commit
        return nil unless @workflow.closer_staging_verified_at?

        Staging::VerifyMerge.declared_commit(@workflow)
      end

      def missing_commit
        AppError.new("Il punto di codice da pubblicare non è stato verificato",
                     code: "R409-WORKFLOW-010", status: :conflict)
      end
    end
  end
end
