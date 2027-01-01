# frozen_string_literal: true

module Ticketing
  # The tickets whose technical analysis still has to be rewritten with labels (CYRA-266).
  #
  # It writes nothing: it is the choice that, when wrong, skips tickets in silence or rewrites the wrong ones.
  # Inside the rake nobody would test it; here it can be tested alone.
  #
  # Organizations do not matter: the AI comes with the system, so it is there for all or for none. CYRA-765
  class RelabelCandidates < ApplicationService
    def initialize(limit: nil)
      @limit = limit
    end

    def call
      candidates = scope.reject { |ticket| already_labelled?(ticket) }
      @limit.present? ? candidates.first(@limit) : candidates
    end

    private

    def scope
      Ticketing::Ticket.where(analysis_relabeled_at: nil)
                       .where.not(technical_analysis: [ nil, "" ])
                       .includes(:project)
                       .order(:created_at)
    end

    # Il filtro sulle etichette vive in Ruby e non in SQL di proposito: il pattern è UNO, quello di
    # Ticketing::RelabelAnalysis, e riscriverlo come regex Postgres vorrebbe dire mantenerne due che
    # devono restare identiche — con la divergenza che si scopre solo a backfill finito.
    def already_labelled?(ticket)
      ticket.technical_analysis.match?(Ticketing::RelabelAnalysis::LABEL_PATTERN)
    end
  end
end
