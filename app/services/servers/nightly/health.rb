# frozen_string_literal: true

module Servers
  module Nightly
    # The check before and after the updates of a server: the first problem as [reason, count], or nil.
    # Sites are counted, never named: who sees the servers may not see every project. CYRA-1460
    class Health < ApplicationService
      def initialize(host:, reported_after: nil)
        @host = host
        @reported_after = reported_after
      end

      def call
        Result.ok(problem)
      end

      private

      def problem
        return [ "host_unreachable", 0 ] unless reporting?
        return [ "services_failed", failed_services ] if failed_services.positive?
        return [ "containers_down", missing_containers ] if @host.container_outage.present?

        sites = sites_down
        [ "sites_down", sites ] if sites.positive?
      end

      def reporting?
        @host.status_up? && @host.last_seen_at.present? && !@host.silent? &&
          (@reported_after.nil? || @host.last_seen_at > @reported_after)
      end

      def failed_services
        ignored = Array(@host.failed_services).count { |name| @host.ignored_service?(name) }
        @host.services_failed.to_i - ignored
      end

      def missing_containers = Array(@host.container_outage["names"]).size

      def sites_down
        Uptime::Monitor.status_down.where(active: true).joins(:project)
                       .where(projects: { organization_id: @host.organization_id }).count
      end
    end
  end
end
