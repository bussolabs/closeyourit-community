# frozen_string_literal: true

module Intake
  class SyncJob < ApplicationJob
    queue_as :batch
    limits_concurrency to: 1, key: ->(id) { id }, duration: 10.minutes, on_conflict: :discard

    def perform(id)
      source = PersonalActionSource.find_by(id:)
      return unless source&.authorization.present?
      return unless source.membership.account.human?

      Current.organization = source.membership.organization
      source.record(Reader.new(source).call)
    rescue Transport::Error, Coworkers::Mcp::Error, ArgumentError, KeyError, TypeError, JSON::ParserError
      source.update!(failed: true) if source&.persisted?
    end
  end
end
