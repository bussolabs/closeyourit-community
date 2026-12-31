# frozen_string_literal: true

module Cli
  module V1
    module Coworkers
      class MacChecksController < Cli::V1::BaseController
        include MacApi
        wrap_parameters false

        def events = dispatch_check(:events)
        def claim = dispatch_check(:claim)
        def renew = dispatch_check(:renew)
        def deliver = dispatch_check(:deliver)
        def recover = dispatch_check(:recover)
        def stop = dispatch_check(:stop)
        def inbox = dispatch_check(:inbox, ::Coworkers::Rooms::Inbox)
        def arrive = dispatch_check(:arrive, ::Coworkers::Rooms::Inbox)
        def accept = dispatch_check(:accept, ::Coworkers::Rooms::Inbox)
        def turn = dispatch_check(:turn, ::Coworkers::Rooms::DirectorDesk)
        def answer = dispatch_check(:answer, ::Coworkers::Rooms::DirectorDesk)

        def take = dispatch_check(:take, ::Coworkers::Goals::Desk)
        def keep = dispatch_check(:keep, ::Coworkers::Goals::Desk)
        def report = dispatch_check(:report, ::Coworkers::Goals::Desk)

        def overview = dispatch_check(:overview, ::Coworkers::MacPanel)
        def say = dispatch_check(:say, ::Coworkers::MacPanel)
        def decide = dispatch_check(:decide, ::Coworkers::MacPanel)
        def settle = dispatch_check(:settle, ::Coworkers::MacPanel)
        def room = dispatch_check(:room, ::Coworkers::MacPanel)

        ::Coworkers::MacPages::KEYS.each_key do |page|
          define_method(page) { dispatch_check(page, ::Coworkers::MacPages) }
        end

        private

        def dispatch_check(operation, dispatcher = ::Coworkers::Assignments::Dispatch)
          result = ::Coworkers::Assignment.transaction(requires_new: true) do
            # The heartbeat takes the same row lock as revocation until the evidence commits.
            contact = pairing.heartbeat(params[:id])
            next contact if contact.err?

            session = Accounts::ApiToken.lock.find_by(id: Current.api_token.id, account: Current.account, organization: Current.organization)
            raise ActiveRecord::Rollback unless session && !session.revoked? && !session.expired?

            response = dispatcher.call(device: contact.value.device, operation:, input: request.request_parameters.except("device_token"))
            raise ActiveRecord::Rollback if session.expired?(at: ::Agents::Leases::Clock.current)

            response
          end
          return render_error("R401-CLIAUTH-001", "Session unavailable", status: :unauthorized) unless result
          return render_error(result.error.code, result.error.message, status: result.error.status) if result.err?

          render_ok(result.value)
        end
      end
    end
  end
end
