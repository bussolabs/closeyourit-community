# frozen_string_literal: true

module Agents
  module Releases
    # CYRA-1030, CYRA-1377 — a release taken back to be redone: the numbers and the live probe of the old one
    # must not serve the new one. Written once for the two paths that do it — «Rimanda allo staging»
    # (Workflows::SendBackToStaging) and a person sending approved work back to be redone
    # (Ticketing::RejectReview) — so the two cannot disagree on what a rewound release keeps.
    #
    # The tags are read BEFORE the workflow is locked (#read_tags): a slow read must not hold it for the
    # others. The writes (#release_numbers!, #close_live_probes!) run inside the caller's transaction.
    class Rewind
      attr_reader :github_error

      def initialize(workflow:, actor:, reason:, now: Time.current, client: nil)
        @workflow = workflow
        @actor = actor
        @reason = reason
        @now = now
        @client = client
      end

      # The tags of the project's repository, or nil if GitHub does not answer. No linked repository:
      # nothing to read, and no staging number to advance. CYRA-1092 — without them the staging number
      # cannot be chosen: it could fall on a tag made by hand, and the release would be refused.
      def read_tags
        repository = @workflow.ticket.project.github_repository
        return @tags = [] if repository.nil?

        @tags = (@client || Github::Client.new).tags(repository.github_installation_id, repository.full_name)
      rescue Github::Client::Error => e
        @github_error = e.code
        @tags = nil
      end

      def number_taken? = @number_taken == true

      # A staging number appeared after #read_tags was skipped (a release claimed in between): it cannot be
      # advanced without the tags, so the caller gives up and the person tries again.
      def tags_missing? = @tags_missing == true

      # L'assegnazione della produzione conserva il vecchio punto di codice, e Releases::Assign la
      # riusa sempre: va tolta, e la prossima leggerà il commit della nuova prova. Il numero di prova
      # avanza (beta.1 → beta.2): quello vecchio può essere già pubblicato e verrebbe rifiutato. Il numero
      # definitivo resta: l'intestazione delle novità sul codice già unito lo usa, e `landed_at` lo dice a
      # Releases::Assign, che altrimenti lo rinumererebbe se un rilascio più alto fosse già stato unito.
      # CYRA-1367 — unless its stable tag is already published: a tag never moves, so the next free patch.
      # `landed_at` nil: the old code never reached the main line, so no heading names its number there.
      def release_numbers!(landed_at)
        Agents::ReleaseAssignment.where(workflow: @workflow, execution_phase: "closer_production").destroy_all

        staging = Agents::ReleaseAssignment.find_by(workflow: @workflow, execution_phase: "closer_staging")
        return true if staging.nil?
        if @tags.nil?
          @tags_missing = true
          return false
        end

        advance_beta!(staging, staging.landed_at || landed_at)
      end

      # Una prova del rilascio ancora aperta verrebbe riusata (Probes::Bind) col vecchio codice. Si
      # chiude scrivendo che l'ha chiusa una persona, come «Segna come rilasciato».
      def close_live_probes!
        @workflow.probes.live.find_each do |probe|
          probe.update!(closed_at: @now, next_check_at: nil,
                        evidence: probe.evidence.to_h.merge("closed_by" => @actor ? "human" : "server", "account_id" => @actor&.id,
                                                            "at" => @now, "reason" => @reason))
        end
      end

      private

      # Lo stesso protocollo di Releases::Assign: la corsa con un'altra lavorazione che prende lo stesso
      # nome la perde l'indice unico del repository, si rilegge e si riprova una volta. In un punto di
      # salvataggio, perché il nome rifiutato non annulli tutto il rimando.
      def advance_beta!(staging, landed_at)
        attempt_number = 0
        current = staging_base(staging)
        begin
          attempt_number += 1
          base = free_base(staging, current)
          # A new number has no heading on the main line yet: the new staging writes it.
          landed = base == current ? landed_at : nil
          version = next_beta(staging, base)
          ApplicationRecord.transaction(requires_new: true) { staging.update!(version:, landed_at: landed) }
          true
        rescue ActiveRecord::RecordNotUnique
          staging.restore_attributes
          retry if attempt_number < Agents::Releases::Assign::ATTEMPTS

          @number_taken = true
          false
        end
      end

      # Il successivo al più alto già preso per quella versione, non solo al proprio: un nome già
      # assegnato altrove violerebbe l'indice unico del repository. CYRA-1092 — e al più alto già nel
      # deposito, anche fatto a mano: quel tag esiste già e la pubblicazione verrebbe respinta.
      def next_beta(staging, base)
        taken = Agents::ReleaseAssignment.where(github_repository_id: staging.github_repository_id)
                                         .where("version LIKE ?", "#{base}-beta.%").pluck(:version)
                                         .map { |version| version[/-beta\.(\d+)\z/, 1].to_i }
        published = Agents::Releases::NextVersion.highest_beta(@tags, base)
        "#{base}-beta.#{[ taken.max.to_i, published ].max + 1}"
      end

      def staging_base(staging) = staging.version.sub(/-beta\.\d+\z/, "")

      # CYRA-1367 — the stable number stays while its tag is not published. Once published, the next patch
      # nobody uses: no tag (stable or trial) and no other workflow of this repository holding it.
      # CYRA-1331 — a number whose run is gone still holds its name.
      def free_base(staging, base)
        return base unless @tags.include?(base)

        held = Agents::ReleaseAssignment.where(github_repository_id: staging.github_repository_id)
                                        .not_of(@workflow).pluck(:version)
                                        .map { |version| version.sub(/-beta\.\d+\z/, "") }
        used = held + @tags.map { |tag| tag.sub(/-beta\.\d+\z/, "") }
        major, minor, patch = base.delete_prefix("v").split(".").map(&:to_i)
        patch += 1 while used.include?("v#{major}.#{minor}.#{patch}")
        "v#{major}.#{minor}.#{patch}"
      end
    end
  end
end
