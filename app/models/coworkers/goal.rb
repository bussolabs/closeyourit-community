# frozen_string_literal: true

module Coworkers
  # What a person wants. One approval covers every task inside the projects and folders it showed.
  class Goal < ApplicationRecord
    self.filter_attributes += %i[title outcome]
    belongs_to :organization, class_name: "Organizations::Organization", inverse_of: false
    belongs_to :account, class_name: "Accounts::Account", inverse_of: false
    belongs_to :message, class_name: "Chat::Message", optional: true, inverse_of: false
    has_many :tasks, -> { order(:position) }, class_name: "Coworkers::Task", inverse_of: :goal, dependent: :delete_all
    attr_readonly :organization_id, :account_id, :title, :outcome

    validates :title, presence: true, length: { maximum: 120 }
    validates :outcome, presence: true, length: { maximum: 2000 }

    def proposed? = status == "proposed"
    def approved? = status == "approved"
  end
end
