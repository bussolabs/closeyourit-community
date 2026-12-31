# frozen_string_literal: true

module Coworkers
  module Rooms
    # Request-local projection. Public channel identifiers are selectors, never credentials.
    class Directory
      def initialize(account:, organization:, storage: nil)
        @storage = storage
        @account = account
        @organization = organization
      end

      def entries
        @entries ||= build
      end

      def favorites = entries.select(&:favorite?)
      def puckies = @puckies ||= @visible.coworker_puckies.order(:name).to_a
      def find(channel) = entries.find { |entry| entry.channel == channel }
      def revision
        identities = entries.sort_by(&:channel).map { |e| [ e.identity, e.team_membership_id, e.title ] }
        Digest::SHA256.hexdigest(JSON.generate([ identities, @project_ids.to_a.sort, @project_links.to_a.sort ]))
      end

      private

      def enabled?
        unless @storage.nil?
          return @storage.is_a?(Storage) && @storage.permits?(account: @account, organization: @organization)
        end

        Coworkers.macs? && @account && @organization &&
          Coworkers.available_to?(account: @account, organization: @organization)
      end

      def build
        return [] unless enabled?

        @member = Connections::CoworkerMembership.internal(@organization).find_by(account_id: @account.id)
        return [] unless @member

        @saved = Connections::CoworkerFavorite.where(membership: @member).joins(:room)
                                               .where(coworkers_rooms: { organization_id: @organization.id })
                                               .pluck("coworkers_rooms.identity").to_set
        @visible = Authorization::VisibleScope.new(account: @account, organization: @organization)
        @project_ids = @visible.projects.pluck(:id).to_set
        @project_links = []
        director = entry("director", I18n.t("member.coworker_chat.director"))
        people = puckies.filter_map { |puck| existing_puck(puck) }
        others = (people + teams).sort_by { |item| [ item.favorite? ? 0 : 1, item.title.downcase, item.channel ] }
        [ director, *others ]
      end

      def existing_puck(puck)
        return unless puck.organization_id == @organization.id && !puck.team_role?

        if puck.team?
          return unless @project_ids.include?(puck.project_id)
        elsif puck.account_id != @account.id
          return
        end
        entry("puck", puck.name, puck_id: puck.id, scope: puck.project_id, project_ids: ([ puck.project_id ] if puck.project_id))
      end

      # Load all authorized teams and role grants as a batch, regardless of the number of projects.
      def teams
        memberships = Connections::CoworkerMembership.where(membership: @member)
                       .preload(team: [ :links, { roles: { grants: :team_project } } ])
        # A partial audience must never turn a shared room into a private channel.
        if @storage
          others = Connections::CoworkerMembership.internal(@organization).where.not(account_id: @storage.account_ids)
          excluded = Connections::CoworkerMembership.where(membership: others).select(:team_id)
          memberships = memberships.where.not(team_id: excluded)
        end
        memberships.flat_map do |link|
          team = link.team
          next [] unless team.organization_id == @organization.id

          shown = team.links.select { |project| @project_ids.include?(project.project_id) }
          @project_links.concat(shown.map(&:id))
          roles = team.roles.filter_map { |puck| role(puck, link) }
          [ entry("team", team.name, link:, project_ids: shown.map(&:project_id)), *distinguish(roles) ]
        end
      end

      def distinguish(roles)
        roles.group_by { |role| role.title.downcase }.values.flat_map do |group|
          next group if group.one?

          width = group.map { |role| role.puck_id.first(8) }.uniq.length == group.length ? 8 : 36
          group.map { |role| role.with(title: "#{role.title} · #{role.puck_id.first(width)}") }
        end
      end

      def role(puck, link)
        return unless puck.role_enabled? && puck.team? && puck.organization_id == @organization.id

        projects = puck.grants.filter_map do |permission|
          project = permission.team_project
          [ project.project_id, permission.id ] if project.team_id == link.team_id && @project_ids.include?(project.project_id)
        end
        return if projects.empty?

        entry("puck", puck.name, link:, puck_id: puck.id, scope: [ link.id, puck.lock_version, *projects.map(&:last).sort ],
              project_ids: projects.map(&:first))
      end

      def entry(kind, title, link: nil, puck_id: nil, scope: nil, project_ids: nil)
        channel = [ kind, puck_id || link&.team_id ].compact.join("-")
        parts = [ @organization.id, channel ]
        parts << @member.id << scope unless kind == "team"
        identity = Digest::SHA256.hexdigest(JSON.generate(parts))
        Entry.new(channel:, title:, kind:, identity:, project_ids:, membership_id: @member.id, team_id: link&.team_id,
                  team_membership_id: link&.id, puck_id:, favorite: @saved.include?(identity), team_name: link&.team&.name)
      end
    end
  end
end
