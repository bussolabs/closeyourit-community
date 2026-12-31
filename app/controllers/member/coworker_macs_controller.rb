# frozen_string_literal: true

module Member
  class CoworkerMacsController < BaseController
    include CoworkerScoped
    permission_not_required "Local pairing only, checked against the owner or organization.manage"

    def destroy
      return head :not_found unless Current.account == Current.true_account && request.local?
      return head :unprocessable_content unless params[:confirm] == "1"

      devices = Coworkers::Device.recoverable_macs(account: Current.account, organization: Current.organization)
      devices.transaction { Coworkers::MacPairing.disconnect_locked(devices.lock.find(params[:id])) }
      redirect_to member_coworkers_path, status: :see_other
    end
  end
end
