# frozen_string_literal: true

module Coworkers
  class Delegation < ApplicationRecord
    self.table_name = "coworkers_delegations"
    belongs_to :assignment, class_name: "Coworkers::Assignment"
    attr_readonly :room_event_id, :assignment_id, :team_id, :leader_id, :puck_id
    self.filter_attributes += %i[proof]

    def self.coordinating(organization)
      live = Device.macs.live.where(organization:).select(:id)
      joins(:assignment).merge(Assignment.where(organization:, status: "waiting", check_device_id: live))
                        .where(delegated_at: nil).where("offered_until > ?", Agents::Leases::Clock.current)
    end
  end
end
