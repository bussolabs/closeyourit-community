# frozen_string_literal: true

module Cli
  module V1
    # Organization-scoped membership management, with protected owner/god targets.
    # Accounts::Update permits display changes but rejects global recovery email changes.
    class MembersController < Cli::V1::BaseController
      include Cli::ProtectedMemberTarget

      before_action -> { require_permission!("members.view") unless authorization.can?("members.manage") },
                    only: :index
      before_action :set_membership, only: %i[update destroy]
      before_action -> { require_permission!("members.edit") }, only: :update
      before_action -> { require_permission!("members.manage") }, only: :destroy
      # One declaration: declaring the same callback twice replaces the first (CYRA-1236).
      before_action :forbid_protected_target!, only: %i[update destroy]

      def index
        scope = Current.organization.memberships.includes(:account).references(:account).order("accounts.email")
        records, meta = paginate(scope)
        render_ok(MemberSerializer.new(records), meta: meta)
      end

      # Keep email in the input so attempted identity changes receive an explicit error.
      def update
        result = ::Accounts::Update.call(account: @membership.account, attributes: account_params)
        if result.ok?
          render_ok(MemberSerializer.new(@membership.reload))
        else
          render_error(result.error.code, result.error.message,
                       status: result.error.status, details: result.error.details)
        end
      end

      def destroy
        result = ::Connections::RemoveMember.call(membership: @membership)
        if result.ok?
          render_no_content
        else
          render_error(result.error.code, result.error.message, status: result.error.status)
        end
      end

      private

      # Anti-BOLA: membership dentro l'org corrente → id di altra org → R404 (prima del gate).
      def set_membership
        @membership = Current.organization.memberships.find(params[:id])
      end

      def account_params
        params.permit(:name, :email, :handle)
      end
    end
  end
end
