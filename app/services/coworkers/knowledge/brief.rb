# frozen_string_literal: true

module Coworkers
  module Knowledge
    # A preparation is a reference, never a cached summary or a grant.
    class Brief < Operation
      LIMIT = 30
      Summary = Data.define(:entries, :revision, :more)
      Preparation = Data.define(:reference, :fingerprint) do
        def read(account:, organization:, query: "")
          Brief.call(account:, organization:, **reference, fingerprint:, query:)
        end
      end

      private

      def writing? = false

      def authorize
        if @options.key?(:delegation_id)
          delegated
        else
          current_run
        end
        super
        raise Denied unless @link
      end

      def current_run
        id = @options[:run_id]
        raise Denied unless uuid?(id)

        run = Run.includes(:account, :puck).find_by!(id:, account_id: @account.id, stop_requested: false,
                                                     status: %w[queued running completed], proposal_superseded: false)
        raise Denied unless run.puck.team_role? && run.puck.organization_id == @organization.id

        @team_id = run.puck.team_id
        @project_id = role_project(run)
        @ceiling = [ run.id, run.puck_id, run.scope["role_grant"], run.parent_run_id ]
      end

      def delegated
        result = Delegations::Access.call(account: @account, organization: @organization, delegation_id: @options[:delegation_id])
        raise Denied if result.err?

        access = result.value
        @team_id = access.team_id
        @project_id = access.project_id
        @ceiling = [ access.assignment_id, access.puck_id, access.parent_puck_id, @options[:delegation_id] ]
      end

      def perform
        keys = [ @account.id, @organization.id, @team_id, @seat.id, @project_id, @link, @ceiling ]
        fingerprint = Digest::SHA256.hexdigest(JSON.generate(keys))
        if @options[:prepare]
          reference = @options.slice(:run_id, :delegation_id).freeze
          return Preparation.new(reference, fingerprint)
        end
        raise Denied if @options.key?(:fingerprint) && @options[:fingerprint] != fingerprint

        query = clean(@options.fetch(:query, ""), max: 100)
        shared = KnowledgeEntry.where(organization_id: @organization.id, team_id: @team_id, project_id: nil, team_project_id: nil)
        rows = shared.or(records).current.matching(query).order(reviewed_at: :desc, id: :desc).limit(LIMIT + 1).to_a
        items = rows.first(LIMIT).map { |row| item(row) }
        revision = Digest::SHA256.hexdigest(JSON.generate([ fingerprint, items.map(&:id) ]))
        Summary.new(items, revision, rows.length > LIMIT)
      end
    end
  end
end
