module Member
  # The Puckies this person can see, as characters in a 3D office (CYRA-1283).
  class CoworkerOfficeController < BaseController
    include CoworkerScoped
    permission_not_required "Shows only Puckies the viewer can already open (CYRA-1283)"

    def index
      @office = Coworkers::Office::Snapshot.new(visible)
      @puckies = @office.puckies
      @latest_runs = @office.latest_runs
      # The local chat adds the director and the teams (CYRA-1495); elsewhere the office holds the personal Puckies.
      entries = helpers.local_coworker_entries
      @crew = Coworkers::Office::Crew.new(entries:, account: Current.account, organization: Current.organization).people
      render :list if params[:view] == "list" && @crew.any?
    end
  end
end
