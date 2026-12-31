# frozen_string_literal: true

module Coworkers
  module Office
    # Both clients start at the viewer's scope. The native app never needs run text or settings.
    class Snapshot
      attr_reader :puckies, :latest_runs, :rooms, :library

      def initialize(visible)
        @puckies = visible.coworker_puckies.order(:name, :id).to_a
        ids = @puckies.map(&:id)
        @latest_runs = Coworkers::Run.latest_by_puck(ids)
        connected = Coworkers::Connection.where(puck_id: ids).distinct.pluck(:puck_id)
        @rooms = Rooms.active_for(@puckies, connected_puck_ids: connected)
        @library = ids.empty? ? [] : reading_list(visible)
      end

      def characters
        @puckies.map do |puck|
          { id: puck.id, name: puck.name, busy: @latest_runs[puck.id]&.active? || false }
        end
      end

      def labels
        scope = "member.coworkers.office_page"
        I18n.t("#{scope}.controls").merge(secrets: I18n.t("#{scope}.discoveries.labels"))
      end

      private

      def reading_list(visible)
        visible.pages.reorder(updated_at: :desc, id: :asc).limit(64).pluck(:id, :title).map do |id, title|
          { id:, title: }
        end
      end
    end
  end
end
