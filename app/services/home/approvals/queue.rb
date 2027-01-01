# frozen_string_literal: true

module Home
  module Approvals
    # The decisions waiting for THIS account, the oldest on top: the reviews it was asked for and the secret
    # changes it may decide. These queries and their gates live only here; the home and the menu read them too.
    # Read only: it returns a value object, not a Result. CYRA-262
    class Queue < ApplicationService
      include Rails.application.routes.url_helpers

      # The cap when no limit is asked for: a longer pile of decisions is an alarm, not a day of work.
      PAGE_LIMIT = 100

      # What the page filters and counts on, in the order of the filter. `waiting` wins over the family
      # (#with_waiting), so every row has one state and the counts add up to the total. CYRA-290, CYRA-593
      WAITING_STATE = "waiting"
      STATES = [ "review", "secret_change", WAITING_STATE ].freeze

      # `items` are sorted, filtered and cut; `total` counts them all and `totals` by state; `filter` and
      # `project` are the filters in force, or nil; `projects` are the choices of the menu. CYRA-319
      Batch = Data.define(:items, :total, :totals, :filter, :projects, :project) do
        def any? = total.positive?

        # What waits for the viewer: the whole queue minus the rows where somebody else has to answer. It is the
        # number next to Approvals in the menu. CYRA-903, CYRA-1173
        def awaiting_viewer = total - totals[WAITING_STATE].to_i
      end

      # Only the number of Batch#awaiting_viewer, for who shows no rows. CYRA-1173
      def self.awaiting_count(...) = call(...).awaiting_viewer

      def initialize(account:, organization:, visible_projects:, visible_tickets:, include_paused: false, limit: nil,
                     state: nil, project: nil)
        @account = account
        @organization = organization
        @visible_projects = visible_projects
        @visible_tickets = include_paused ? visible_tickets : visible_tickets.operational
        @limit = limit || PAGE_LIMIT
        # A made-up state or project means no filter: a wrong address must not empty a page that is only read.
        @filter = state.to_s.presence_in(STATES)
        @project = project.to_s.presence
      end

      # In this order: mark (who waits for an answer becomes `waiting`), count by state, filter and cut. The
      # counts come from the sources and not from the rows, which are at most `@limit`.
      def call
        sources = [ review_source, secret_change_source ]
        items = order(with_waiting(sources.flat_map { |source| source.fetch(:items) }))
        totals = totals_by_state(sources)
        visible = @filter ? items.select { |item| item.state == @filter } : items
        Batch.new(items: visible.first(@limit), total: totals.values.sum, totals: totals, filter: @filter,
                  projects: choosable_projects(sources), project: project_filter&.key)
      end

      private

      # Looked up among the projects I see, not among the loaded rows: a project whose decisions fall past the
      # cut is a valid filter, and one without decisions answers with an empty queue. CYRA-790
      def project_filter
        return @project_filter if defined?(@project_filter)

        @project_filter = (@visible_projects.find_by(key: @project) if @project)
      end

      # The projects with something in the queue, past the cut included. The one in force stays in the list even
      # when it is empty, or it could not be switched off. CYRA-790
      def choosable_projects(sources)
        ids = sources.flat_map { |source| source.fetch(:project_ids) }.uniq
        ids |= [ project_filter.id ] if project_filter
        return [] if ids.empty?

        @visible_projects.where(id: ids).map { |project| project_ref(project) }.sort_by(&:key)
      end

      def project_ref(project)
        @project_refs ||= {}
        @project_refs[project.id] ||= Feed::ProjectRef.new(key: project.key, name: project.name)
      end

      # The counts of the sources, minus the rows #with_waiting moved: call it AFTER. A row past the cut is not
      # loaded, so it stays counted in its family.
      def totals_by_state(sources)
        totals = Hash.new(0)
        sources.each { |source| source.fetch(:totals).each { |state, count| totals[state] += count } }
        @reclassified.to_h.each do |state, count|
          totals[state] -= count
          totals[WAITING_STATE] += count
        end
        totals.reject { |_, count| count.zero? }
      end

      # What waits for ME first, the oldest on top; at the bottom what I already asked about.
      def order(items)
        items.sort_by { |item| [ item.waiting_since ? 1 : 0, item.sort_at ] }
      end

      # The tickets in a review status with me as reviewer. The rule is Ticketing::Ticket.awaiting_review_by, the
      # same of the "waiting for you" counter on board and list; a closed ticket is out. CYRA-316, CYRA-374
      def review_source
        base = @visible_tickets.awaiting_review_by(@account)
        project_ids = base.distinct.pluck(:project_id)
        base = base.where(project_id: project_filter.id) if project_filter
        rows = base.order(:updated_at).limit(@limit).includes(:project, :status)
        # One query for the page: which ones have delivered work to read. CYRA-863
        reported_ids = Ticketing::Report.delivered.where(ticket_id: rows.map(&:id)).distinct.pluck(:ticket_id).to_set
        items = rows.map do |ticket|
          track_ticket("review:#{ticket.id}", ticket.id)
          item(
            kind: :review, icon: "clipboard-check", tone: :indigo,
            title: t("review.title", code: ticket.code),
            subtitle: ticket.title, code: ticket.code,
            meta: ticket.project.key, project: project_ref(ticket.project), sort_at: ticket.updated_at,
            dom_id: "home_review_#{ticket.id}", key: "review:#{ticket.id}", state: "review",
            bulk_approvable: can_manage_ticket?(ticket.project),
            ticket_status: ticket_status_badge(ticket), no_report: reported_ids.exclude?(ticket.id)
          )
        end
        { items: items, totals: { "review" => base.count }, project_ids: project_ids }
      end

      # The secret changes this account may decide. Who sees and who decides is known by the service, which also
      # keeps out my own requests (four eyes).
      def secret_change_source
        pending = Secrets::ChangeRequests::Pending.new(account: @account, projects: @visible_projects)
        decidable = pending.requests.select { |change_request| pending.can_decide?(change_request) }
        project_ids = decidable.map(&:project_id).uniq
        decidable = decidable.select { |request| request.project_id == project_filter.id } if project_filter
        items = decidable.first(@limit).map do |change_request|
          item(
            kind: :secret_change, icon: "key", tone: :amber,
            title: t("secret_change.title", name: change_request.name),
            subtitle: "#{change_request.project.name} · #{change_request.environment.label}",
            meta: change_request.requested_by&.name, project: project_ref(change_request.project),
            sort_at: change_request.created_at,
            dom_id: "home_secret_#{change_request.id}", key: "secret_change:#{change_request.id}",
            state: "secret_change",
            bulk_approvable: true
          )
        end
        { items: items, totals: { "secret_change" => decidable.size }, project_ids: project_ids }
      end

      # I asked for details and nobody answered yet: the row stays, at the bottom, and its state becomes
      # `waiting`. The event is written AFTER the comment with the question, so a later comment is an answer.
      # CYRA-290
      def with_waiting(items)
        asked_at = Ticketing::Event.where(ticket_id: @ticket_by_key&.values&.uniq || [],
                                          action: Decide::ASK_ACTION).group(:ticket_id).maximum(:created_at)
        return items if asked_at.empty?

        replied_at = Ticketing::Comment.where(ticket_id: asked_at.keys).group(:ticket_id).maximum(:created_at)
        items.map do |item|
          ticket_id = @ticket_by_key&.[](item.key)
          asked = ticket_id && asked_at[ticket_id]
          next item if asked.blank? || (replied_at[ticket_id] && replied_at[ticket_id] > asked)

          (@reclassified ||= Hash.new(0))[item.state] += 1
          item.with(waiting_since: asked, state: WAITING_STATE)
        end
      end

      def track_ticket(key, ticket_id)
        (@ticket_by_key ||= {})[key] = ticket_id
      end

      # The checkbox of a row follows the rule of Detail::Card#bulk_approvable?, which stays the gate. CYRA-284
      def can_manage_ticket?(project)
        manage_by_project.fetch(project.id) { manage_by_project[project.id] = resolver.can?("tickets.edit", scope: project) }
      end

      def manage_by_project = @manage_by_project ||= {}

      def resolver
        @resolver ||= Authorization::Resolver.new(account: @account, organization: @organization)
      end

      # A row opens its card. The address comes from the KEY, here and not in the sources, so a new row cannot
      # forget it. CYRA-630
      def item(**attributes)
        kind, id = attributes.fetch(:key).split(":", 2)
        Feed.item(**attributes, url: member_home_approvals_item_path(kind: kind, id: id))
      end

      # Label and color of the ticket's status, ready for the badge. CYRA-316
      def ticket_status_badge(ticket) = Feed::Badge.new(label: ticket.status.display_label, color: ticket.status.color)

      # The words are the home's: the pile shows the same titles.
      def t(key, **options)
        I18n.t("member.home.#{key}", **options)
      end
    end
  end
end
