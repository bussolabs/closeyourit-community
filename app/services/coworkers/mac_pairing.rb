# frozen_string_literal: true

module Coworkers
  # The device proves possession separately from the account session. A revoked digest is never reusable.
  class MacPairing
    Receipt = Data.define(:device, :created)

    def initialize(account:, organization:, token:)
      @account = account
      @organization = organization
      @digest = Device.digest(token) if token.is_a?(String) && token.match?(/\A[a-f0-9]{64}\z/)
    end

    def pair(confirmed:, replace: false)
      return invalid unless confirmed == true && @digest

      Device.transaction(requires_new: true) do
        @organization.lock!
        existing = Device.lock.find_by(token_digest: @digest)
        next missing if existing && !owned?(existing)
        next forbidden unless manager?
        next contact(existing) if existing
        current = Device.macs.live.lock.where(organization: @organization)
        # A lost access must not keep the only place forever. Somebody else's Mac is never taken away from here.
        next occupied if current.any? { |device| !replace || !owned?(device) }

        current.each { |device| self.class.disconnect_locked(device) }

        device = Device.macs.create!(organization: @organization, account: @account, name: "Puckies · Mac",
                                     token_digest: @digest, last_seen_at: Time.current)
        Result.ok(Receipt.new(device, true))
      end
    rescue ActiveRecord::RecordNotUnique
      occupied
    end

    def heartbeat(id)
      with_device(id) do |device|
        next missing if device.revoked_at?
        next forbidden unless manager?

        contact(device)
      end
    end

    def self.disconnect_locked(device)
      return if device.revoked_at?

      now = Time.current
      device.update!(revoked_at: now)
      RoomEvent.pending.where(device_id: device.id).update_all(withdrawn_at: now, updated_at: now)
    end

    def disconnect(id)
      with_device(id) do |device|
        self.class.disconnect_locked(device)
        Result.ok(nil)
      end
    end

    private

    def with_device(id)
      return invalid unless @digest

      Device.transaction do
        device = Device.macs.lock.find_by(id:, account: @account, organization: @organization, token_digest: @digest)
        device && @account.human? ? yield(device) : missing
      end
    end

    def contact(device)
      return missing if device.revoked_at?

      device.update!(last_seen_at: Time.current)
      Result.ok(Receipt.new(device, false))
    end

    def owned?(device)
      device.purpose == "mac" && device.account_id == @account.id && device.organization_id == @organization.id
    end

    def manager?
      @account.human? && Connections::Membership.internal_actor?(account: @account, organization: @organization) &&
        Authorization::Resolver.new(account: @account, organization: @organization).can?("organization.manage")
    end

    def missing
      Result.err(AppError.new("Mac unavailable", code: "R404-COWORKERS-010", status: :not_found))
    end

    def forbidden
      Result.err(AppError.new("Organization management required", code: "R403-COWORKERS-010", status: :forbidden))
    end

    def invalid
      Result.err(AppError.new("Invalid pairing request", code: "R422-COWORKERS-010"))
    end

    def occupied
      Result.err(AppError.new("A Mac is already paired", code: "R409-COWORKERS-010", status: :conflict))
    end
  end
end
