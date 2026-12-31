# frozen_string_literal: true

module Coworkers
  module Plans
    class Operation < ApplicationService
      SIZE = 20
      PROBLEMS = {
        missing: [ "R404-COWORKERS-031", :not_found ], invalid: [ "R422-COWORKERS-031", :unprocessable_content ],
        conflict: [ "R409-COWORKERS-031", :conflict ], stale: [ "R409-COWORKERS-032", :conflict ]
      }.freeze

      class Refusal < StandardError
        attr_reader :reason

        def initialize(reason)
          @reason = reason
          super(reason.to_s)
        end
      end

      def initialize(account:, organization:, device_id:, **options)
        @account = account
        @organization = organization
        @device_id = device_id
        @options = options
      end

      def call
        reject(:missing) unless Rails.env.local? && !Coworkers.remote? && @account&.human? && @organization && uuid?(@device_id)
        # SQL debug binds can include the entire plan, including private file paths.
        Rails.logger.silence(Logger::INFO) { execute }
      rescue Refusal => error
        failure(error.reason)
      rescue ActiveRecord::RecordNotFound
        failure(:missing)
      rescue ActiveRecord::RecordNotUnique
        failure(:conflict)
      end

      private

      def execute
        ApplicationRecord.uncached do
          PlanBranch.transaction(requires_new: true) do
            @device = Device.macs.live.lock.find_by!(id: @device_id, account: @account, organization: @organization)
            member = Connections::CoworkerMembership.internal(@organization).find_by!(account_id: @account.id)
            @account = member.account
            reject(:missing) unless Coworkers.available_to?(account: @account, organization: @organization)
            @visible = Authorization::VisibleScope.new(account: @account, organization: @organization)
            Result.ok(perform)
          end
        end
      end

      def reject(reason) = raise(Refusal, reason)
      def uuid?(value) = value.is_a?(String) && Assignments::Claim::UUID.match?(value)

      def failure(reason)
        code, status = PROBLEMS.fetch(reason)
        Result.err(AppError.new("Plan unavailable", code:, status:))
      end

      def records
        ceiling = Run.where(account: @account, puck_id: @visible.coworker_puckies.personal.select(:id),
                            kind: "chat", channel: %w[web app], parent_run_id: nil).where(<<~SQL.squish)
          coworkers_runs.scope @> jsonb_build_object(
            'listed', TRUE, 'project_ids', jsonb_build_array(coworkers_plan_branches.project_id::text)
          )
        SQL
        tickets = @visible.tickets.where("ticketing_tickets.project_id = coworkers_plan_branches.project_id")
        PlanBranch.where(organization: @organization, account_id: @account.id, device_id: @device.id,
                         run_id: ceiling.select(:id), ticket_id: tickets.select(:id))
      end
    end
  end
end
