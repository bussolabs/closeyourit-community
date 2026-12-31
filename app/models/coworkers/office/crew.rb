# frozen_string_literal: true

module Coworkers
  module Office
    # The director and the colleagues of the local chat. Someone is at the desk only while the Mac renews that work.
    class Crew
      DIRECTOR_LOOK = "19"
      LOOKS = (("01".."20").to_a - [ DIRECTOR_LOOK ]).freeze

      Person = Data.define(:id, :name, :team, :channel, :state, :task, :last_at) do
        def busy? = %i[working deciding].include?(state)
        def look = id == "director" ? DIRECTOR_LOOK : Crew.look(id)
        def character = { id:, name:, busy: busy?, mascot: look }
      end

      # The same colleague keeps the same look on every device.
      def self.look(id) = LOOKS[Digest::SHA256.hexdigest(id).first(8).hex % LOOKS.size]

      def initialize(entries:, account:, organization:)
        @entries = entries.select { |entry| entry.director? || (entry.kind == "puck" && entry.team_id) }
        @account = account
        @organization = organization
      end

      def people = @people ||= @entries.sort_by { |entry| [ entry.director? ? 0 : 1, entry.team_name.to_s.downcase, entry.title.downcase ] }.map { |entry| person(entry) }

      private

      def person(entry)
        task = tasks.fetch(entry.puck_id, []).min_by { |item| ORDER.index(item.status) } if entry.puck_id
        Person.new(id: entry.puck_id || "director", name: entry.title, team: entry.team_name, channel: entry.channel,
                   state: state(entry.puck_id, task), task: (task.title if task && projects.include?(task.project_id)), last_at: last[entry.puck_id])
      end

      ORDER = %w[working blocked delivered open].freeze
      private_constant :ORDER

      def state(puck_id, task)
        return task.attempts.last&.live? ? :working : :unknown if task&.status == "working"
        return :deciding if deciding.include?(puck_id)

        case task&.status
        when "blocked" then :waiting
        when "delivered" then :review
        when "open" then :assigned
        else :idle
        end
      end

      def tasks
        @tasks ||= Task.joins(:goal).where(account_id: @account.id, organization_id: @organization.id, puck_id: @entries.filter_map(&:puck_id), status: ORDER)
                       .where(coworkers_goals: { status: "approved" }).preload(:attempts).order(:position).group_by(&:puck_id)
      end

      # Access to a project can end while a task on it is still open: the state stays true, the title stays out.
      def projects = @projects ||= Authorization::VisibleScope.new(account: @account, organization: @organization).projects.pluck(:id).to_set

      # A nil Puck is the director.
      def turns = Turn.where(account_id: @account.id, organization_id: @organization.id)
      def deciding = @deciding ||= turns.waiting.where(offered_until: Time.current..).pluck(:puck_id).to_set

      def last
        @last ||= turns.where.not(answered_at: nil).group(:puck_id).maximum(:answered_at)
                       .merge(TaskAttempt.where(puck_id: @entries.filter_map(&:puck_id)).group(:puck_id).maximum(:created_at)) { |_, a, b| [ a, b ].max }
      end
    end
  end
end
