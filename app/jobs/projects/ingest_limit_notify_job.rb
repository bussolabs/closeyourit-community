# frozen_string_literal: true

module Projects
  # Sends the daily data limit notice out of the request that was refused (CYRA-1249).
  class IngestLimitNotifyJob < ApplicationJob
    queue_as :notifications

    def perform(project_id, day)
      project = Projects::Project.includes(:organization).find_by(id: project_id)
      return if project.nil?

      Projects::IngestLimit::Notify.call(project:, day: Date.iso8601(day))
    end
  end
end
