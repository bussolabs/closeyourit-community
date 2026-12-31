# frozen_string_literal: true

module Coworkers
  module Rooms
    # A name in a message, filename or attachment never selects a participant.
    class Routing
      Choice = Data.define(:id, :name, :identity, :projects, :token)
      attr_reader :choices, :lead, :device_id, :revision

      def initialize(account:, organization:, entry:, directory:)
        @entry = entry
        @choices = []
        return unless entry.team_id || entry.director?

        @device_id = Device.macs.live.where(account:, organization:).pick(:id)
        return if entry.director?

        roles = directory.entries.select { |row| row.puck_id && row.team_id == entry.team_id }
        roles.select! { |row| row.puck_id == entry.puck_id } unless entry.team?
        root = self.class.root_id(organization, entry.team_id) if entry.team?
        parts = [ entry.identity, entry.team_membership_id, device_id, root, roles.map(&:identity).sort ]
        @revision = Digest::SHA256.hexdigest(JSON.generate(parts))
        @choices = roles.map do |role|
          token = verifier.generate(role.puck_id, purpose: revision)
          Choice.new(role.puck_id, role.title, role.identity, role.project_ids, token)
        end
        @lead = entry.team? ? choices.find { |choice| choice.id == root } : choices.first
      end

      def selection(mention, body, project_id)
        return if mention == "inform"

        raise ActiveRecord::RecordNotFound if mention == "lead" && (!lead || !device_id)

        targeted = !mention.nil? && mention != "" && mention != "lead"
        role = targeted ? resolve(mention) : lead
        return unless device_id && role && request_text?(body)

        raise ActiveRecord::RecordNotFound if project_id && !role.projects.include?(project_id)

        mode = targeted ? "mention" : @entry.team? ? "lead" : "direct"
        { device_id:, recipient_id: role.id, recipient_identity: role.identity, routing: mode }
      end

      def allowed(project_id)
        options = [ "inform" ]
        options << "lead" if lead&.projects&.include?(project_id)
        options.concat(choices.filter_map { |item| item.token if item.projects.include?(project_id) }) if @entry.team?
        options
      end

      def recipient(event, project_id)
        role = event.routing == "mention" ? choices.find { |item| item.id == event.recipient_id } : lead
        return unless role && role.id == event.recipient_id && role.identity == event.recipient_identity
        return if project_id && !role.projects.include?(project_id)

        role
      end

      def self.root_id(organization, team_id)
        # Filtering invisible roles first would promote a subordinate to acting lead.
        roots = Puck.where(team_id:, organization:, visibility: "team", role_enabled: true)
                    .where.not(id: Connections::PuckSupervisor.select(:puck_id)).limit(2).ids
        roots.first if roots.one?
      end

      private

      def resolve(token)
        raise ActiveRecord::RecordNotFound unless @entry.team? && token.is_a?(String) && device_id

        id = verifier.verified(token, purpose: revision)
        choices.find { |item| item.id == id } || raise(ActiveRecord::RecordNotFound)
      end

      def verifier = Rails.application.message_verifier(:coworker_room_mention)

      def request_text?(body)
        # Match the composer. Quotes and code blocks stay informational even with a preselected role.
        !body.match?(/\A[[:space:]\p{Cf}]*(?:[>«“"'‘]|~~~|```|\z)/u)
      end
    end
  end
end
