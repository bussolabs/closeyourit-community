# frozen_string_literal: true

module Knowledge
  class GovernanceJob < ApplicationJob
    queue_as :default

    def perform(page_id:)
      page = Page.find_by(id: page_id)
      return unless page&.status_published?

      Current.organization = page.organization
      version = page.updated_at
      rules = InterpretPolicy.call([ page.title, page.body, page.tech_spec ].join("\n"))
      results = {}
      if rules.any?
        page.policy_projects.preload(:github_repository).find_each do |project|
          results[project.id] = RepositoryPolicy.new(project.github_repository).evaluate(rules)
        end
      end
      page.with_lock do
        next unless page.status_published? && page.updated_at == version

        page.update_columns(governance: { rules: rules.map(&:to_h), results:, checked_at: Time.current.iso8601 })
      end
    end
  end
end
