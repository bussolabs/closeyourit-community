# frozen_string_literal: true

module Coworkers
  module Rooms
    class Favorite < Operation
      private

      def perform
        selected = @options[:selected]
        return unavailable if @entry.director? || ![ true, false ].include?(selected)

        if selected
          room.favorites.find_or_create_by!(membership_id: @entry.membership_id, team_membership_id: @entry.team_membership_id)
        else
          record = Room.find_by(organization: @organization, identity: @entry.identity)
          record&.favorites&.find_by(membership_id: @entry.membership_id)&.destroy!
        end
        Result.ok(@entry)
      end
    end
  end
end
