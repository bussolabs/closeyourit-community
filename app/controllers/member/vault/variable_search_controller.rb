# frozen_string_literal: true

module Member
  module Vault
    # Project permissions and environment access are evaluated together in the search.
    class VariableSearchController < Member::BaseController
      permission_not_required "SearchAccess checks secrets.read or secrets.manage per visible project."

      # CYRA-694 — filtri ricordati (memoria per-indirizzo, vedi RememberableFilters).
      remembers_filters :project, :environment, :q, only: :index

      def index
        @search = ::Secrets::VariableSearch.call(
          projects: visible.projects, account: Current.account, organization: Current.organization,
          query: params[:q],
          project_id: params[:project],
          environment_code: params[:environment],
          sort: params[:sort],
          page: params[:page],
          per: params[:per]
        )
      end
    end
  end
end
