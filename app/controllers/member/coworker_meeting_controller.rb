# frozen_string_literal: true

module Member
  # The daily summary of the local teams: off until the person chooses an hour (CYRA-1493).
  class CoworkerMeetingController < BaseController
    include CoworkerScoped
    permission_not_required "Shows only the viewer's own summaries, on projects they can open (CYRA-1493)"
    before_action :require_local_viewer
    PROPOSED = { hour: 9, minute: 0, time_zone: "Europe/Rome", paused: true }.freeze

    def show
      @puckies = visible.coworker_puckies.order(:name).to_a
      @plan = plan
      @meetings = @plan.persisted? ? @plan.meetings.limit(14).to_a : []
      @meeting = @meetings.find { |meeting| meeting.id == params[:meeting] } || @meetings.first
      @teams = Coworkers::Team.where(organization: Current.organization).joins(:projects).merge(visible.projects).distinct.order(:name).to_a
      @tasks = Coworkers::Task.where(id: Array(@meeting&.lines).pluck("task"), account_id: Current.account.id, project_id: visible.projects.select(:id))
                              .preload(:team, :goal, ticket: :project).index_by(&:id)
      @mac_seen_at = Coworkers::Device.macs.live.where(account: Current.account, organization: Current.organization).pick(:last_seen_at)
    end

    def update
      saved = plan.update(params.expect(plan: %i[hour minute time_zone paused]))
      redirect_to member_coworker_meeting_path, status: :see_other,
                  **(saved ? { notice: t("member.coworker_meeting.saved") } : { alert: t("member.coworker_meeting.invalid") })
    end

    private

    def plan
      @plan ||= Coworkers::MeetingPlan.find_or_initialize_by(organization: Current.organization, account: Current.account) { |new| new.assign_attributes(PROPOSED) }
    end
  end
end
