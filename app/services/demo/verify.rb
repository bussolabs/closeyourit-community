# frozen_string_literal: true

module Demo
  # Reject a mixed-use installation before taking a baseline or reopening restored data.
  class Verify < ApplicationService
    def call
      raise "Demo not explicitly enabled" unless App::PublicDemo.enabled?

      visitor = Accounts::Account.find_by!(email: App::PublicDemo.visitor_email)
      raise "Unsafe visitor credentials" if visitor.god? || !visitor.authenticate(App::PublicDemo.visitor_password)
      raise "Unexpected accounts" if Accounts::Account.where(god: false).where.not(id: visitor.id).exists?
      raise "Public administrator password" if Accounts::Account.where(god: true).any? { |account| account.authenticate(App::PublicDemo.visitor_password) }
      organization = Organizations::Organization.find_by!(slug: App::PublicDemo::ORGANIZATION_SLUG)
      raise "Unexpected organizations" unless Organizations::Organization.count == 1
      raise "Unsafe membership" unless organization.memberships.sole.account_id == visitor.id && organization.memberships.sole.member?
      verify_examples(organization)
      verify_integrations(organization)
      true
    end

    private

    def verify_examples(organization)
      raise "Unexpected projects" unless organization.projects.pluck(:name).sort == Seed::PROJECTS.map(&:second).sort
      raise "Unexpected tickets" unless organization.tickets.pluck(:title).sort == Seed::TICKETS.map(&:second).sort
      raise "Unexpected pages" unless organization.knowledge_pages.pluck(:title).sort == Seed::PAGES.map(&:first).sort
    end

    def verify_integrations(organization)
      collections = [ organization.alerting_rules, organization.alerting_channels, organization.integration_credentials,
                      organization.api_tokens, Uptime::Monitor.all, Accounts::ApiToken.all, ActiveStorage::Blob.all ]
      raise "External integration, token or upload present" if collections.any?(&:exists?)
    end
  end
end
