# frozen_string_literal: true

module Coworkers
  module Delegations
    # The chat identifies the lead. Only the user's later plan decision permits the selected path.
    class Mandate
      Choice = Data.define(:labels, :identity) do
        def fields = { "delegation" => labels, "mandate" => identity }
        def specialist_id = identity.last.last.first
      end

      attr_reader :event, :project_id, :ticket_id, :choices

      def initialize(account:, organization:, device_id:, event_id:)
        @account = account
        @organization = organization
        raise ActiveRecord::RecordNotFound unless event_id.is_a?(String) && Assignments::Claim::UUID.match?(event_id)

        @event = RoomEvent.where(organization_id: organization.id, account_id: account.id, device_id:, routing: "lead",
                                 withdrawn_at: nil, action: nil).where.not(accepted_at: nil).find(event_id)
        verify_request!
        @choices = paths
      end

      def self.fields_for(proposal, ticket, identity)
        return unless identity.is_a?(Array) && identity.last.is_a?(Array) && identity.last.last.is_a?(Array)

        run = proposal.coworkers_run
        return unless run && !run.untrusted_thread? && proposal.payload["check"] == Plans::Terms::BUNDLE

        source = new(account: proposal.account, organization: proposal.organization, device_id: proposal.payload["check_device_id"],
                     event_id: identity.first)
        return unless source.ticket_id == ticket.id && source.project_id == ticket.project_id

        source.choices.find { |choice| choice.identity == identity }&.fields
      rescue ActiveRecord::RecordNotFound
        nil
      end

      private

      def verify_request!
        result = Rooms::Receipt.call(account: @account, organization: @organization, channel: event.channel, event:)
        raise ActiveRecord::RecordNotFound unless result.ok?

        message = event.message
        @ticket_id = message.coworker_ticket_id
        @project_id = message.coworker_project_id
        raise ActiveRecord::RecordNotFound unless ticket_id && project_id && message.coworker_link_id

        @team = Team.where(organization: @organization).find(event.team_id)
        access = Teams::Access.call(account: @account, organization: @organization, team_id: @team.id)
        raise ActiveRecord::RecordNotFound unless access.ok?

        @access = access.value
      end

      def paths
        roles = @access.roles.select { |_, role| role.grants.key?(project_id) }
        denied = Rule.where(puck_id: roles.keys, action: "start_agent_work", decision: "deny").pluck(:puck_id)
        roles = roles.except(*denied)
        parents = Connections::PuckSupervisor.where(puck_id: roles.keys).pluck(:puck_id, :supervisor_id).to_h
        roles.keys.filter_map do |id|
          route = [ id ]
          while route.first != event.recipient_id && route.size <= Tools::MAX_DEPTH
            route.unshift(parents[route.first])
          end
          next unless route.first == event.recipient_id && route.size.between?(2, Tools::MAX_HANDOFFS + 1)
          next unless route.uniq == route && route.all? { |key| roles.key?(key) }

          choice(route, roles)
        end
      end

      def choice(route, roles)
        ids = [ @team.id, *route ]
        return unless ids.map { |id| id.first(8) }.uniq.size == ids.size

        labels = ids.map do |id|
          name = id == @team.id ? @team.name : roles.fetch(id).name
          return if name.blank? || name.match?(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/)

          label = "#{name.strip} · #{id.first(8)}"
          return if label.encode("UTF-16LE").bytesize > 2048

          label
        end
        grants = route.map { |id| [ id, roles[id].grants.fetch(project_id), roles[id].version ] }
        Choice.new(labels, [ event.id, event.message_id, @team.id, @team.hierarchy_version, @access.membership_id, grants ])
      end
    end
  end
end
