# frozen_string_literal: true

module Coworkers
  module Rooms
    Entry = Data.define(:channel, :title, :kind, :identity, :membership_id, :team_id, :team_membership_id,
                        :puck_id, :favorite, :team_name, :project_ids) do
      def director? = kind == "director"
      def team? = kind == "team"
      def favorite? = director? || favorite

      def room_attributes
        { identity:, kind:, team_id:, puck_id:, membership_id: team? ? nil : membership_id }
      end
    end
  end
end
