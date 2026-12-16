# frozen_string_literal: true

module Cli
  module ProtectedMemberTarget
    private

    # Run after the permission gate; only owners and gods can manage protected targets. CYRA-1236
    def forbid_protected_target!
      return if actor_privileged?
      return unless @membership.owner? || @membership.account.god?

      Rails.logger.warn(
        "Protected member #{action_name} denied (CLI) — account=#{Current.account&.id} " \
        "org=#{Current.organization&.id} target=#{@membership.id} path=#{request.path}"
      )
      protected_action = action_name == "destroy" || controller_name == "roles"
      message = protected_action ? I18n.t!("member.protected_member", locale: :en) : "Permission denied"
      render_error("R403-CLIAUTH-002", message, status: :forbidden)
    end

    # CLI authenticates only the bearer account, without session impersonation or true_account.
    # A browser's god session must not elevate a different account's token. CYRA-1236
    def actor_privileged?
      Authorization::VisibleScope.unscoped?(account: Current.account, organization: Current.organization)
    end
  end
end
