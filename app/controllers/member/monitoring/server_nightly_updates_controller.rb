# frozen_string_literal: true

module Member
  module Monitoring
    # The switch of the nightly security updates of one server. Same key as the operational actions:
    # turning it on authorizes commands on the machine. CYRA-1460
    class ServerNightlyUpdatesController < Member::BaseController
      include Indexable

      before_action -> { require_permission!("servers.execute") }
      before_action :set_host

      def update
        enabled = params[:enabled] == "1"
        return back(alert: t("member.servers.nightly_updates.database_excluded")) if enabled && @host.database?
        if enabled && !@host.host_tokens.active.exists?
          return back(alert: t("member.servers.action_queue.agent_upgrade_required"))
        end

        @host.update!(nightly_updates: enabled)
        back(notice: t("member.servers.nightly_updates.#{enabled ? 'turned_on' : 'turned_off'}"))
      end

      private

      def back(**flash_options)
        redirect_to member_monitoring_server_path(@host, tab: "operations"), **flash_options
      end

      def set_host = @host = visible.servers.find(params[:server_id])
    end
  end
end
