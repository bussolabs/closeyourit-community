# frozen_string_literal: true

module Secrets
  # Apply the same metadata boundary to matches, project totals and absent cells.
  class SearchAccess
    def initialize(projects:, account:, organization:)
      @projects = projects.where(organization_id: organization.id)
      @account = account
      @resolver = Authorization::Resolver.new(account:, organization:)
    end

    def filter(scope, environment: :environment_id)
      # Keep each project's own environment set paired with it, including overrides.
      allowed.group_by { |_id, ids| ids }.reduce(scope.none) do |result, (ids, entries)|
        result.or(scope.where(project_id: entries.map(&:first)).where(environment => ids))
      end
    end

    def environments(project)
      ids = allowed.fetch(project.id, [])
      project.environments.select { |env| ids.include?(env.id) }
    end

    private

    def allowed
      @allowed ||= begin
        projects = @projects.preload(:environments).select do |project|
          @resolver.can?("secrets.read", scope: project) || @resolver.can?("secrets.manage", scope: project)
        end
        policies = EnvironmentAccess.for_projects(account: @account, projects:)
        projects.to_h do |project|
          policy = policies.fetch(project.id)
          environments = project.environments.select { |env| env.active? && policy.allowed?(env.code) }
          [ project.id, environments.map(&:id).sort ]
        end
      end
    end
  end
end
