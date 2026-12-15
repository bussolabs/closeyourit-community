# frozen_string_literal: true

module Agents
  class PullRequestOperationJob < ApplicationJob
    queue_as :maintenance

    def perform(id = nil)
      if id
        record = PullRequestOperation.find_by(id:)
        Agents::PullRequests::Reconcile.call(record:) if record
      else
        PullRequestOperation.where(pending: true).order(:updated_at).limit(50).pluck(:id).each do |record_id|
          self.class.perform_later(record_id)
        end
      end
    end
  end
end
