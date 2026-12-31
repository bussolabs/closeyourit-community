# frozen_string_literal: true

module Intake
  class RefreshJob < ApplicationJob
    queue_as :maintenance

    def perform
      PersonalActionSource.where.not(authorization: nil).find_each { |source| SyncJob.perform_later(source.id) }
    end
  end
end
