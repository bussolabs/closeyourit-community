# frozen_string_literal: true

module Coworkers
  module Knowledge
    class Operation < ApplicationService
      class Denied < StandardError; end
      class Conflict < StandardError; end
      class Invalid < StandardError; end

      Item = Data.define(:id, :title, :body, :source, :version, :kind, :status, :author_name, :reviewer_name,
                         :created_at, :reviewed_at, :retired_at, :suggested_by_role, :external, :reviewed_by_role, :review_note)

      def initialize(account:, organization:, team_id: nil, project_id: nil, **options)
        @account = account
        @organization = organization
        @team_id = team_id
        @project_id = project_id
        @options = options
      end

      def call
        raise Denied unless Rails.env.local? && !Coworkers.remote? && @account && @organization

        Rails.logger.silence(Logger::INFO) do
          ApplicationRecord.uncached do
            KnowledgeEntry.transaction(requires_new: true) do
              authorize
              before = authority
              result = perform
              # READ COMMITTED can see a newly published version after the reader lost access.
              unless writing? || result.is_a?(Brief::Preparation)
                authorize
                raise Denied unless before == authority
              end
              Result.ok(result)
            end
          end
        end
      rescue Denied, ActiveRecord::RecordNotFound
        failure(:not_found, "R404-COWORKERS-052")
      rescue Conflict, ActiveRecord::RecordNotUnique
        failure(:conflict, "R409-COWORKERS-052")
      rescue Invalid, ActiveRecord::RecordInvalid, EncodingError, ArgumentError
        failure(:unprocessable_content, "R422-COWORKERS-052")
      end

      private

      def failure(status, code)
        Result.err(AppError.new("Knowledge unavailable", code:, status:))
      end

      def writing? = true
      def uuid?(value) = value.is_a?(String) && Assignments::Claim::UUID.match?(value)
      def authority = [ @teams, @team_id, @seat&.id, @manager, @links, @project_id, @ceiling ]

      def authorize
        actors = Connections::CoworkerMembership.internal(@organization).preload(:account)
        actors = actors.lock("FOR UPDATE OF connections_memberships") if writing?
        member = actors.find_by!(account_id: @account.id)
        @account = member.account
        raise Denied unless Coworkers.available_to?(account: @account, organization: @organization)

        @teams = Team.joins(:memberships).where(organization: @organization, connections_coworker_memberships: { membership_id: member.id })
                     .order(:name, :id).pluck(:id, :name).to_h
        @team_id ||= @teams.keys.first unless writing?
        return if !writing? && @teams.empty? && @team_id.nil? && @project_id.nil?

        raise Denied unless @teams.key?(@team_id)

        @team = Team.where(organization: @organization).lock(writing?).find(@team_id)
        @seat = @team.memberships.find_by!(membership: member)
        @manager = Authorization::Resolver.new(account: @account, organization: @organization).can?("organization.manage")
        projects = Authorization::VisibleScope.new(account: @account, organization: @organization).projects
        @links = @team.links.where(project_id: projects.select(:id)).pluck(:project_id, :id).to_h
        @link = @links[@project_id]
        raise Denied if !@project_id.nil? && !@link
      end

      def authorized_source(id, account_id)
        raise Denied unless @link && uuid?(id)

        run = Run.includes(:puck, :account).find_by!(id:, account_id:, status: "completed", kind: "chat",
                                                     stop_requested: false, proposal_superseded: false)
        raise Denied unless run.puck.team_id == @team.id && run.puck.organization_id == @organization.id
        raise Denied unless role_project(run) == @project_id

        run
      end

      def role_project(run)
        current = run
        depth = 0
        while current.parent_run_id
          depth += 1
          current = current.parent_run
          raise Denied unless depth <= Tools::MAX_DEPTH && current && current.puck.team_id == run.puck.team_id
          raise Denied unless %w[queued running completed].include?(current.status) && !current.proposal_superseded?
        end
        projects = Scope.snapshot(run).project_ids
        raise Denied unless projects.one?

        projects.first
      end

      def records
        KnowledgeEntry.where(organization_id: @organization.id, team_id: @team_id, project_id: @project_id, team_project_id: @link)
      end

      def item(row)
        Item.new(row.id, row.title, row.body, row.source, row.version, row.project_id ? "project" : "team", row.status,
                 row.author_name, row.reviewer_name, row.created_at, row.reviewed_at, row.retired_at, row.author_puck_id.present?,
                 row.external, row.reviewer_puck_id.present?, row.review_note)
      end

      def clean(value, max:)
        raise Invalid unless value.is_a?(String) && value.valid_encoding? && !value.include?("\0") && value.length <= max

        value.strip
      end

      def receipt
        purpose = [ @account.id, @organization.id, @team_id, @seat.id, @project_id, @link ].join("/")
        verifier = Rails.application.message_verifier(:coworker_knowledge)
        return verifier.generate(SecureRandom.uuid, purpose:, expires_in: 1.hour) unless writing?
        return SecureRandom.uuid unless @options.key?(:token)

        token = @options[:token]
        id = verifier.verified(token, purpose:) if token.is_a?(String)
        raise Denied unless uuid?(id)

        id
      end
    end
  end
end
