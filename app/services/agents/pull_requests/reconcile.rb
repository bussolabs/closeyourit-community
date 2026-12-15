# frozen_string_literal: true

module Agents
  module PullRequests
    class Reconcile < ApplicationService
      def initialize(record:, client: Github::Client.new)
        @record = record
        @client = client
      end

      def call
        # Only remote workers serialize here; local decisions hold no lock during HTTP. CYRA-1335
        ApplicationRecord.connection_pool.with_connection do |connection|
          key = connection.quote("agent-pull:#{@record.id}")
          locked = connection.select_value("SELECT pg_try_advisory_lock(hashtextextended(#{key}, 0))")
          return unless locked

          begin
            reconcile
          ensure
            connection.execute("SELECT pg_advisory_unlock(hashtextextended(#{key}, 0))")
          end
        end
      end

      private

      def reconcile
        @record.reload
        return unless @record.pending?

        @key = @record.operation_key
        return finish("stale_workflow") unless current?
        return finish("foreign_project") unless @record.repository.project_id == @record.ticket.project_id

        @coordinates = [ @record.repository.github_installation_id, @record.repository.full_name, @record.number ]
        remote = @client.pull_request(*@coordinates)
        return finish("merged") if remote["merged"] || remote["merged_at"].present?
        return finish("unverified_provenance") unless agent_owned?(remote)
        link_pull_request(remote)
        return finish("stale_workflow") unless current?

        @record.desired_state == "closed" ? close(remote) : reopen(remote)
      rescue Github::Client::Error => e
        retryable = e.transient? && ![ 400, 401, 422 ].include?(e.http_status)
        intent.update_all(last_error: e.code, pending: retryable, updated_at: Time.current)
        raise if retryable
      rescue IOError, SystemCallError, SocketError
        intent.update_all(last_error: "network_error", updated_at: Time.current)
        raise
      end

      def agent_owned?(remote)
        return false if @record.repository.pull_requests.exists?(number: @record.number, human_created: true)
        linked = @record.repository.pull_requests.find_by(number: @record.number)
        return false if linked&.ticket_id.present? && linked.ticket_id != @record.ticket_id

        @bot = @client.app_bot_login
        return false if @bot.blank?

        created = Time.zone.parse(remote["created_at"].to_s)
        remote.dig("user", "type") == "Bot" && remote.dig("user", "login") == @bot &&
          remote.dig("head", "repo", "full_name") == @record.repository.full_name &&
          remote.dig("head", "ref").to_s.match?(/\Aticket\/#{Regexp.escape(@record.ticket.code)}(?:-|\z)/) &&
          created && created >= @record.origin_started_at.change(usec: 0) && created <= @record.recorded_at
      rescue ArgumentError
        false
      end

      def link_pull_request(remote)
        pull = @record.repository.pull_requests.find_or_initialize_by(number: @record.number)
        return if pull.ticket_id.present? && pull.ticket_id != @record.ticket_id

        pull.update!(ticket: @record.ticket, title: remote.fetch("title"), html_url: remote.fetch("html_url"),
                     head_ref: remote.dig("head", "ref"), state: remote.fetch("state"))
      end

      def close(remote)
        return finish if remote["state"] == "closed"
        return finish("unknown_remote_state") unless remote["state"] == "open"

        return finish("human_reopened") if human_reopened?

        @client.comment_pull_request_once(*@coordinates, marker: "<!-- cyra-operation:#{@key} -->",
                                         body: "The automated run was cancelled or set aside. The branch is preserved.")
        return finish("stale_workflow") unless current?

        latest = @client.pull_request(*@coordinates)
        return finish("remote_state_changed") unless latest["state"] == "open" && !latest["merged"] && latest["merged_at"].blank?
        return finish("unverified_provenance") unless agent_owned?(latest)
        return finish("stale_workflow") unless current?

        return finish("human_reopened") if human_reopened?

        response = @client.update_pull_request_state(*@coordinates, state: "closed")
        transition = @client.pull_request_last_transition(*@coordinates)
        return finish("closure_receipt_missing") unless closure_by_us?(response, transition)

        # Preserve the receipt even if restart changed the intent while GitHub was responding.
        @record.update_columns(closed_at_remote: response["closed_at"], closed_event_id: transition["id"])
        update_local_state("closed")
        finish
      end

      def human_reopened?
        transition = @client.pull_request_last_transition(*@coordinates)
        transition && transition["event"] == "reopened" && transition.dig("actor", "login") != @bot
      end

      def reopen(remote)
        return finish if remote["state"] == "open"
        return finish("closure_not_verified") unless remote["state"] == "closed" && @record.closed_event_id.present?

        return finish("closure_not_verified") unless recorded_closure?(remote)

        head = remote.dig("head", "ref")
        @client.ref(@coordinates[0], @coordinates[1], "heads/#{head}")
        latest = @client.pull_request(*@coordinates)
        return finish("unverified_provenance") unless agent_owned?(latest)
        return finish("closure_not_verified") unless recorded_closure?(latest)
        return finish("stale_workflow") unless current?

        response = @client.update_pull_request_state(*@coordinates, state: "open")
        return finish("recovery_not_confirmed") unless response["state"] == "open"

        @record.update_columns(closed_at_remote: nil, closed_event_id: nil)
        update_local_state("open")
        finish
      end

      def closure_by_us?(remote, transition)
        remote["state"] == "closed" && !remote["merged"] && remote["merged_at"].blank? && remote["closed_at"].present? &&
          transition && transition["id"].present? && transition["event"] == "closed" && transition.dig("actor", "login") == @bot &&
          transition["created_at"] == remote["closed_at"]
      end

      def recorded_closure?(remote)
        transition = @client.pull_request_last_transition(*@coordinates)
        closure_by_us?(remote, transition) && transition["id"] == @record.closed_event_id &&
          remote["closed_at"] == @record.closed_at_remote
      end

      def current?
        return false unless intent.exists?

        workflow = Agents::Workflow.find_by(id: @record.workflow_id, ticket_id: @record.ticket_id)
        return false unless workflow && !workflow.completed_at?
        return false if workflow.ticket.agent_lease&.human?

        (workflow.cancelled_at? || workflow.set_aside_at?) == (@record.desired_state == "closed")
      end

      def intent = Agents::PullRequestOperation.where(id: @record.id, operation_key: @key)

      def update_local_state(state)
        @record.repository.pull_requests.where(number: @record.number, ticket_id: @record.ticket_id)
               .update_all(state: Github::PullRequest.states.fetch(state), updated_at: Time.current)
      end

      def finish(error = nil)
        intent.update_all(pending: false, last_error: error, updated_at: Time.current)
      end
    end
  end
end
