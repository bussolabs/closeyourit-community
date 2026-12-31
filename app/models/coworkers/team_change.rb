# frozen_string_literal: true

module Coworkers
  # What the director or a team lead decided, for whom and why. It survives an undo.
  class TeamChange < ApplicationRecord
    belongs_to :organization, class_name: "Organizations::Organization", inverse_of: false
    belongs_to :account, class_name: "Accounts::Account", inverse_of: false
    belongs_to :message, class_name: "Chat::Message", optional: true, inverse_of: false
    belongs_to :turn, class_name: "Coworkers::Turn", optional: true, inverse_of: false
    attr_readonly :organization_id, :account_id, :message_id, :turn_id, :position, :action, :reason, :team_id, :puck_id, :actor_puck_id
  end
end
