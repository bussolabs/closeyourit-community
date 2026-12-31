# frozen_string_literal: true

module Cli
  module V1
    module Coworkers
      module TeamApi
        extend ActiveSupport::Concern
        include LocalApi

        included do
          before_action :require_internal_member
        end

        private

        def require_internal_member
          return if Connections::CoworkerMembership.internal(Current.organization).exists?(account_id: Current.account.id)

          render_error("R403-COWORKERS-003", "Team access denied", status: :forbidden)
        end

        def require_team_management
          require_permission!("organization.manage")
        end

        def manage(action, **attributes)
          result = ::Coworkers::Teams::Manage.call(account: Current.account, organization: Current.organization, action:, **attributes)
          return render_error(result.error.code, result.error.message, status: result.error.status) if result.err?
          return render_no_content if action == :unlink

          data = { id: result.value.id }
          result.value.previously_new_record? ? render_created(data) : render_ok(data)
        end
      end
    end
  end
end
