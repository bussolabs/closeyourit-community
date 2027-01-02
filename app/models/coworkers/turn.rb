# frozen_string_literal: true

module Coworkers
  # One message to the director, a team lead or a colleague, a memory a lead must review, or the work of a goal.
  # The person's Mac takes it and answers at most once.
  class Turn < ApplicationRecord
    ATTEMPTS = 3
    LEASE = 5.minutes

    belongs_to :organization, class_name: "Organizations::Organization", inverse_of: false
    belongs_to :account, class_name: "Accounts::Account", inverse_of: false
    belongs_to :puck, class_name: "Coworkers::Puck", optional: true, inverse_of: false
    belongs_to :passed_by, class_name: "Coworkers::Puck", optional: true, inverse_of: false
    belongs_to :message, class_name: "Chat::Message", optional: true, inverse_of: false
    belongs_to :knowledge_entry, class_name: "Coworkers::KnowledgeEntry", optional: true, inverse_of: false
    belongs_to :goal, class_name: "Coworkers::Goal", optional: true, inverse_of: false
    attr_readonly :organization_id, :account_id, :message_id, :device_id, :puck_id, :knowledge_entry_id, :goal_id, :passed_by_id
    self.filter_attributes += %i[reply]

    scope :waiting, -> { where(status: "waiting") }

    def self.open_for(message, puck_id: nil)
      device_id = Device.macs.live.where(account_id: message.author_id, organization_id: message.organization_id).pick(:id)
      return unless device_id

      create!(message:, device_id:, puck_id:, account_id: message.author_id, organization_id: message.organization_id)
    end

    # The lead answers the same message after the colleague, in the same chat.
    def self.pass(message, from:, to:)
      device_id = Device.macs.live.where(account_id: message.author_id, organization_id: message.organization_id).pick(:id)
      return unless device_id

      create!(message:, device_id:, puck_id: to, passed_by: from, account_id: message.author_id, organization_id: message.organization_id)
    end

    def self.open_review(entry, account:, puck_id:)
      device_id = Device.macs.live.where(account_id: account.id, organization_id: entry.organization_id).pick(:id)
      create!(knowledge_entry: entry, device_id:, puck_id:, account:, organization_id: entry.organization_id) if device_id
    end

    # One waiting call for each lead and goal, however many things happened meanwhile.
    def self.open_work(goal, puck_id:)
      device_id = Device.macs.live.where(account_id: goal.account_id, organization_id: goal.organization_id).pick(:id)
      return if device_id.nil? || waiting.exists?(goal_id: goal.id, puck_id:)

      create!(goal:, device_id:, puck_id:, account_id: goal.account_id, organization_id: goal.organization_id)
    end

    def review? = knowledge_entry_id.present?
    def passed? = passed_by_id.present?

    # The first answer to a message keeps its changes on the message, every other turn on itself.
    def changes_source = goal_id || passed? ? { turn_id: id } : { message_id: }
    def leased?(now = Time.current) = offered_until.present? && offered_until > now
  end
end
