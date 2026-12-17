# frozen_string_literal: true

module Demo
  # CYRA-1079 — fills the public demo's organization with English sample projects, tickets, errors,
  # ideas and knowledge pages. Unlike db/seeds/demo_data.rb it runs in production and creates one account
  # only: the visitors', with the password chosen in DEMO_ACCOUNT_PASSWORD. Never the development
  # personas, whose passwords are written in the code. No monitor, alert rule or integration: nothing
  # here sends a message or calls an address, and the only addresses are the reserved example ones.
  # Does nothing when the organization is already there, so it can run at every boot.
  class Seed < ApplicationService
    class NotConfigured < StandardError; end

    PROJECTS = [
      [ "SHOP", "Storefront", "indigo", "The public web shop: catalog, cart and checkout." ],
      [ "PAY", "Payments API", "emerald", "The service that charges cards and answers the payment webhooks." ],
      [ "APP", "Mobile App", "violet", "The iOS and Android app customers use to follow their orders." ]
    ].freeze

    # project key, title, status, priority, given, when, then, expected
    TICKETS = [
      [ "SHOP", "Checkout button does nothing on Safari 17", "open", "high",
        "a cart with two items on Safari 17", "I press Checkout after changing a quantity",
        "nothing happens", "the payment page opens" ],
      [ "SHOP", "Logo looks blurry on retina screens", "in_review", "low",
        "a laptop with a retina screen", "I open the home page", "the logo is blurry", "the logo is sharp" ],
      [ "SHOP", "Search misses product names with an apostrophe", "in_progress", "medium",
        "a product called Children's Raincoat", "I search for children's", "no result is found", "the raincoat is listed" ],
      [ "PAY", "Webhook retries create duplicate orders", "in_progress", "high",
        "a payment webhook that timed out", "the provider sends it again", "the order is created twice",
        "the second delivery is recognised and ignored" ],
      [ "PAY", "Rate-limited responses lack a Retry-After header", "open", "medium",
        "many requests in a short time", "the API answers 429", "there is no Retry-After header",
        "the answer says when to try again" ],
      [ "PAY", "Refund total rounded the wrong way", "resolved", "low",
        "an order of 10.005 refunded in full", "the refund is issued", "10.00 is refunded", "10.01 is refunded" ],
      [ "APP", "Order list does not refresh after payment", "open", "medium",
        "an order just paid in the app", "I go back to the order list", "the order still reads unpaid",
        "the order reads paid" ],
      [ "APP", "Dark mode badges are hard to read", "closed", "low",
        "the app in dark mode", "I look at the status badges", "the text barely shows", "the contrast meets WCAG AA" ]
    ].freeze

    # project key, title, culprit, events in the last two days
    ERRORS = [
      [ "PAY", "Stripe::CardError: Your card was declined", "PaymentsController#create", 14 ],
      [ "PAY", "Net::ReadTimeout: Net::ReadTimeout", "Webhooks::Deliver#perform", 9 ],
      [ "SHOP", "TypeError: Cannot read properties of undefined (reading 'price')", "cart.js:142", 7 ],
      [ "SHOP", "ChunkLoadError: Loading chunk 312 failed", "checkout.js:1", 3 ],
      [ "APP", "NSInvalidArgumentException: unrecognized selector sent to instance", "OrderListViewController", 5 ]
    ].freeze

    IDEAS = [
      [ "SHOP", "Shareable wish lists", "Customers copy links one by one to share what they would like.",
        "A wish list with its own link." ],
      [ "PAY", "Pay in three instalments", "Large orders are abandoned at the payment step.",
        "Offer three monthly payments above a set amount." ],
      [ "APP", "Back-in-stock notifications", "Customers come back every day to check a sold-out product.",
        "Let them ask to be told when it is available again." ]
    ].freeze

    PAGES = [
      [ "How we release to production", :guide, "Merge to main, wait for the checks, then tag the release. " \
                                                "The deploy starts from the tag and can be rolled back from the same page." ],
      [ "Why the queues live in PostgreSQL", :decision, "One database to back up and watch is simpler than two. " \
                                                        "We revisit this choice if the queue grows past what one server holds." ],
      [ "Runbook: the shop is down", :guide, "Check the status page, then the last deploy, then the database health. " \
                                             "Every name and address in this demo is fictional." ]
    ].freeze

    def call
      raise NotConfigured, "Demo not explicitly enabled" unless App::PublicDemo.enabled?

      email = App::PublicDemo.visitor_email
      password = App::PublicDemo.visitor_password
      raise NotConfigured, "DEMO_ACCOUNT_EMAIL and DEMO_ACCOUNT_PASSWORD are required" if email.blank? || password.blank?
      return if Organizations::Organization.exists?(slug: App::PublicDemo::ORGANIZATION_SLUG)

      ActiveRecord::Base.transaction do
        if Organizations::Organization.exists? || Accounts::Account.exists?
          raise NotConfigured, "The demo requires an empty installation"
        end
        @visitor = visitor(email, password)
        @organization = organization
        projects = create_projects
        create_tickets(projects)
        create_errors(projects)
        create_ideas(projects)
        create_pages(projects)
      end
      @organization
    end

    private

    def visitor(email, password)
      account = Accounts::Account.new(email:)
      raise NotConfigured, "DEMO_ACCOUNT_EMAIL names an administrator" if account.god?

      account.name = "Demo Visitor"
      account.locale = "en"
      account.password = password
      account.save!
      account
    end

    def organization
      organization = Organizations::Organization.create!(name: "Example Company", slug: App::PublicDemo::ORGANIZATION_SLUG,
                                                         created_by: @visitor)
      Connections::Membership.create!(account: @visitor, organization:, role: :member)
      Types::InstallDefaults.call(organization:, created_by: @visitor)
      Authorization::InstallDefaultRoles.call(organization:, created_by: @visitor)
      role = organization.roles.create!(name: "Demo Visitor", created_by: @visitor)
      keys = Authorization::Catalog.keys.select { |key| key.end_with?(".view") }
      Authorization::SetRolePermissions.call(role:, permission_keys: keys, actor: @visitor,
                                             known_current: [], enforce_grant: false)
      Authorization::AccountRole.create!(account: @visitor, organization:, role:)
      organization
    end

    def create_projects
      web = @organization.platforms.where(code: "web")
      PROJECTS.to_h do |key, name, color, description|
        project = Projects::Project.create!(organization: @organization, key:, name:, color:, description:,
                                            created_by: @visitor)
        project.platforms = web
        Connections::ProjectMembership.create!(account: @visitor, project:)
        [ key, project ]
      end
    end

    def create_tickets(projects)
      TICKETS.each do |key, title, status, priority, given, when_step, then_step, expected|
        ticket = Ticketing::Ticket.new(project: projects.fetch(key), title:, reporter: @visitor,
                                       status: @organization.ticket_statuses.find_by!(code: status),
                                       priority: @organization.ticket_priorities.find_by!(code: priority))
        ticket.scenarios.build(position: 0, step_given: given, step_when: when_step, step_then: then_step,
                               step_expected: expected)
        ticket.save!
      end
    end

    def create_errors(projects)
      now = Time.current
      ERRORS.each_with_index do |(key, title, culprit, count), index|
        project = projects.fetch(key)
        times = Array.new(count) { |n| now - (n * 47 / count.to_f).hours - 10.minutes }
        group = Errors::Group.create!(project:, fingerprint: "demo-#{index}", title:, culprit:, level: :error,
                                      status: :unresolved, events_count: count, users_count: index + 1,
                                      first_seen_at: times.min, last_seen_at: times.max)
        times.each_with_index do |at, n|
          Errors::Event.create!(group:, project:, event_id: "demo-#{index}-#{n}", occurred_at: at, created_at: at,
                                level: :error, environment: "production", payload: { "message" => title })
        end
      end
    end

    def create_ideas(projects)
      IDEAS.each do |key, title, problem, solution|
        Ideas::Idea.create!(project: projects.fetch(key), author: @visitor, title:, problem:, solution:, stakeholders: [])
      end
    end

    def create_pages(projects)
      PAGES.each do |title, kind, body|
        page = Knowledge::Page.new(organization: @organization, created_by: @visitor, title:, kind:, body:)
        page.projects << projects.fetch("SHOP")
        page.save!
      end
    end
  end
end
