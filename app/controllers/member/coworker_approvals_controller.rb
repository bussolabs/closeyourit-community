# frozen_string_literal: true

module Member
  # Everything of the Puckies that waits for the person, in one place (CYRA-1510). The chat endpoints take the answer.
  class CoworkerApprovalsController < BaseController
    include CoworkerScoped
    permission_not_required "Shows only the viewer's own goals and tasks, on projects they can open (CYRA-1510)"
    before_action :require_local_viewer

    def index
      waiting = helpers.coworker_waiting
      @goals = waiting.goals
      @tasks = waiting.tasks
      @puckies = visible.coworker_puckies.order(:name).to_a
    end
  end
end
