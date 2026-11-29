# frozen_string_literal: true

module Notifications
  # Rilascio delle email TRATTENUTE dalle quiet hours (status :held, CYRA-208). Le quiet hours sono
  # per-utente e per-organizzazione (Alerting::Preference#quiet_now?): un'email immediata scattata nel
  # silenzio nasce :held (canale email di Notifications::Deliver) invece di :skipped, così NON è più persa. Questo giro
  # ricorrente raggruppa le :held per (account, organizzazione) e, per i soli gruppi ORA fuori dal
  # silenzio, invia UN riepilogo (Notifications::DigestMailer.summary) e passa le righe a :pending fino
  # alla conferma di uscita, o a :failed se la posta rinuncia (CYRA-1225). I gruppi
  # ancora in silenzio restano :held per il giro successivo → consegna alla prima finestra utile.
  # Vuoto → no-op; idempotente (una volta :pending non rientrano nello scope). Ricorrente in
  # config/recurring.yml. Solo email: in-app/telegram non hanno quiet hours, quindi non producono :held.
  class ReleaseHeldJob < ApplicationJob
    queue_as :notifications

    def perform
      held = Alerting::Notification.status_held.where(via: :email)

      held.group_by { |n| [ n.account_id, n.organization_id ] }.each do |(account_id, organization_id), notifications|
        account = Accounts::Account.find_by(id: account_id)
        organization = Organizations::Organization.find_by(id: organization_id)
        next if account.nil? || organization.nil?
        next if Alerting::Preference.for(account: account, organization: organization).quiet_now?

        release(account, organization, notifications)
      end
    end

    private

    # Enqueueing is not delivering: the rows go :pending before the enqueue, so a second run does not
    # resend them, and Notifications::DeliveryObserver marks them sent when the message leaves. An email
    # given up marks them failed, not held again (Notifications::EmailInFlight, CYRA-1225).
    def release(account, organization, notifications)
      ids = notifications.map(&:id)
      Notifications::EmailInFlight.start(ids)
      Notifications::EmailInFlight.track(ids, Notifications::DigestMailer.summary(account, organization, notifications).deliver_later)
    end
  end
end
