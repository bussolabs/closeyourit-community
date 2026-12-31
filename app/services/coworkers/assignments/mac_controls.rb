# frozen_string_literal: true

module Coworkers
  module Assignments
    # Only the requester can see personal checks. Resolve the original run ceiling and live
    # visibility in the same query before paginating, including on repeated stop requests.
    class MacControls < ApplicationService
      SIZE = 20
      Row = Data.define(:id, :version, :objective, :status, :attempt_id, :phase, :created_at, :stop_requested_at, :device_id, :revoked)
      Page = Data.define(:rows, :more)

      def initialize(account:, organization:, page: 1)
        @account = account
        @organization = organization
        @page = page.to_s.to_i.clamp(1, 100_000)
      end

      def call
        ordered = records.order(Arel.sql("CASE status WHEN 'reserved' THEN 0 WHEN 'waiting' THEN 1 ELSE 2 END"))
                         .order(created_at: :desc, id: :desc).offset((@page - 1) * SIZE).limit(SIZE + 1)
                         .preload(:events).to_a
        checks = ordered.first(SIZE)
        active = checks.select { |record| record.status == "reserved" }
        deadlines = Ticketing::Ticket.where(id: active.map(&:ticket_id)).pluck(:execution_claim_id, :execution_claim_until).to_h
        now = Agents::Leases::Clock.current
        live_ids = Device.macs.live.where(organization: @organization, account: @account, id: checks.map(&:check_device_id)).ids.to_set
        rows = checks.map { |record| self.class.row(record, deadlines:, now:, live_ids:) }
        Result.ok(Page.new(rows, ordered.size > SIZE))
      end

      def self.row(record, deadlines: {}, now: Agents::Leases::Clock.current, live_ids: nil)
        live_ids ||= Device.macs.live.where(organization_id: record.organization_id, account_id: record.account_id, id: record.check_device_id).ids
        start = record.events.find { |event| event.kind == "reserved" }
        status = record.status
        if status == "reserved"
          deadline = deadlines[start&.attempt_id]
          status = "review" if !start || !deadline || deadline <= now || record.expires_at <= now ||
                               start.created_at + Preview::CHECK_LIMIT <= now || record.recovery_phase == "uncertain"
          status = "stop_requested" if record.stop_requested_at && record.recovery_phase != "uncertain"
        end
        Row.new(record.id, record.version, record.objective, status, start&.attempt_id, record.recovery_phase, record.created_at,
                record.stop_requested_at, record.check_device_id, !live_ids.include?(record.check_device_id))
      end

      def records
        return Assignment.none unless Rails.env.local? && !Coworkers.remote? && @account && @organization
        return Assignment.none unless Coworkers.available_to?(account: @account, organization: @organization)

        member = Connections::CoworkerMembership.internal(@organization).find_by(account_id: @account.id)
        return Assignment.none unless member

        visible = Authorization::VisibleScope.new(account: member.account, organization: @organization)
        runs = Run.where(account: member.account, parent_run_id: nil, kind: "chat", channel: %w[web app]).where(<<~SQL.squish)
          coworkers_runs.puck_id = coworkers_assignments.puck_id AND
          coworkers_runs.scope @> jsonb_build_object(
            'listed', TRUE, 'project_ids', jsonb_build_array(coworkers_assignments.project_id::text)
          )
        SQL
        Assignment.where(organization: @organization, account_id: @account.id, project_id: visible.projects.select(:id),
                         puck_id: visible.coworker_puckies.personal.select(:id), run_id: runs.select(:id))
                  .where(check_device_id: Device.macs.where(organization: @organization, account: member.account).select(:id))
      end
    end
  end
end
