# frozen_string_literal: true

module Projects
  # Cancella un progetto mantenendo l'ordine condiviso con il gate dispatch:
  # policy project-scoped → project. La FK può così eliminare le policy senza invertire
  # il lock policy → project già detenuto da Agents::Limits::Reserve.
  class Destroy < ApplicationService
    def initialize(project:)
      @project = project
    end

    def call
      ApplicationRecord.transaction do
        Agents::LimitPolicy.where(project: @project).order(:id).lock.load
        @project.lock!
        release_repository!
        @project.destroy!
      end
      Result.ok(true)
    end

    private

    # CYRA-1399 — il repository se ne va col progetto, ma le righe degli agenti non hanno cascade su
    # di lui: stessa regola di Moves::Github (CYRA-879). Il legame facoltativo si svuota, i numeri di
    # versione se ne vanno: senza progetto non hanno più un deposito da nominare.
    def release_repository!
      ids = ::Github::Repository.where(project_id: @project.id).select(:id)
      Agents::DeliveryCandidate.where(repository_id: ids).update_all(repository_id: nil)
      Agents::ReleaseAssignment.where(github_repository_id: ids).delete_all
    end
  end
end
