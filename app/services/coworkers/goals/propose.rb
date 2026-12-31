# frozen_string_literal: true

module Coworkers
  module Goals
    # The director divides a request into tasks for the teams. Nothing starts before the person approves.
    # Teams::Direct has already checked the message, its author and their permission.
    class Propose < ApplicationService
      FIELDS = %w[after folder outcome project team title].freeze
      LIMIT = 20
      Invalid = Class.new(StandardError)
      Unavailable = Class.new(StandardError)

      def initialize(account:, organization:, title:, outcome:, tasks:, message: nil, lead: nil)
        @account = account
        @organization = organization
        @message = message
        @lead = lead
        @title = title
        @outcome = outcome
        @tasks = tasks
      end

      def call
        raise Invalid unless [ @title, @outcome ].all?(String) && @tasks.is_a?(Array) && @tasks.size.between?(1, LIMIT)

        Goal.transaction(requires_new: true) do
          goal = Goal.create!(organization: @organization, account: @account, message: @message,
                              title: @title.strip, outcome: @outcome.strip)
          @written = {}
          @tasks.each_with_index { |fields, position| write(goal, fields, position) }
          Result.ok(goal)
        end
      rescue Unavailable
        failure("project_unavailable")
      rescue Invalid, ActiveRecord::RecordInvalid
        failure("invalid")
      end

      private

      def write(goal, fields, position)
        raise Invalid unless fields.is_a?(Hash) && fields.keys.sort == FIELDS && fields["after"].is_a?(Array)
        raise Invalid unless fields.values_at("title", "outcome", "team", "project", "folder").all?(String)

        name = fields["title"].strip
        raise Invalid if @written.key?(name)

        # Only earlier tasks can be named, so the order never closes a circle.
        blockers = fields["after"].uniq.map { |title| @written[title] || raise(Invalid) }
        link = team_project(fields["team"], fields["project"])
        task = goal.tasks.create!(organization_id: goal.organization_id, account_id: goal.account_id, team: link.team,
                                  project: link.project, author_puck_id: @lead&.id, position:, title: name, outcome: fields["outcome"].strip, folder: fields["folder"])
        blockers.each { |blocker| task.links.create!(blocker:) }
        @written[name] = task
      end

      def team_project(team, key)
        links.find { |link| link.team.name.casecmp?(team.strip) && link.project.key == key } || raise(Unavailable)
      end

      # Only projects a person gave to a team the requester belongs to.
      def links
        @links ||= begin
          member = Connections::CoworkerMembership.internal(@organization).where(account_id: @account.id)
          teams = Team.joins(:memberships).where(organization: @organization, connections_coworker_memberships: { membership_id: member.select(:id) })
          teams = teams.where(id: @lead.team_id) if @lead
          visible = Authorization::VisibleScope.new(account: @account, organization: @organization).projects
          Connections::CoworkerProject.where(team_id: teams.select(:id), project_id: visible.select(:id)).preload(:team, :project).to_a
        end
      end

      def failure(reason) = Result.err(AppError.new(reason, code: "R422-COWORKERS-061"))
    end
  end
end
