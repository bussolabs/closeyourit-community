# frozen_string_literal: true

module Cli
  module V1
    module Coworkers
      class MacPlansController < Cli::V1::BaseController
        include LocalApi
        include MacApi
        wrap_parameters false
        IDENTITY = %w[device_token expected_account_id expected_organization_id].freeze

        def index = perform(%w[page]) { |context, input| ::Coworkers::Plans::List.call(**context, page: input["page"]) }

        def decide
          perform(%w[decision plans]) do |context, input|
            ::Coworkers::Plans::Decide.call(**context, decision: input["decision"], plans: input["plans"], source: "mac")
          end
        end

        private

        def perform(keys)
          body = request.request_parameters
          return render_error("R422-COWORKERS-031", "Invalid request", status: :unprocessable_content) unless body.keys.sort == (IDENTITY + keys).sort
          unless body["expected_account_id"] == Current.account.id && body["expected_organization_id"] == Current.organization.id
            return render_error("R403-COWORKERS-031", "Identity changed", status: :forbidden)
          end

          result = ::Coworkers::Device.transaction(requires_new: true) do
            contact = pairing.heartbeat(request.path_parameters.fetch(:id))
            next contact if contact.err?

            session = Accounts::ApiToken.lock.find_by(id: Current.api_token.id, account: Current.account, organization: Current.organization)
            raise ActiveRecord::Rollback unless session && !session.revoked? && !session.expired?

            context = { account: Current.account, organization: Current.organization, device_id: contact.value.device.id }
            outcome = yield(context, body)
            raise ActiveRecord::Rollback if session.expired?(at: ::Agents::Leases::Clock.current)

            outcome
          end
          return render_error("R401-CLIAUTH-001", "Session unavailable", status: :unauthorized) unless result
          return render_error(result.error.code, result.error.message, status: result.error.status) if result.err?

          render_ok(result.value)
        end
      end
    end
  end
end
