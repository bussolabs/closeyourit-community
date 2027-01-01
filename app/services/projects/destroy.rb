# frozen_string_literal: true

module Projects
  # Deletes a project with everything that belongs to it. The row is locked first, like in a move or a save.
  class Destroy < ApplicationService
    def initialize(project:)
      @project = project
    end

    def call
      ApplicationRecord.transaction do
        @project.lock!
        @project.destroy!
      end
      Result.ok(true)
    end
  end
end
