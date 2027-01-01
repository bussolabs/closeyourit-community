# frozen_string_literal: true

module Ticketing
  module StalledEpics
    # Sends the stalled-epic notice to whoever has to act and to the epic's assignee: in-app always,
    # Telegram or email when ticket notices are on. The fingerprint is in the dedup key, so the same
    # situation is never sent twice and a changed one is (CYRA-1155).
    class Notify < ApplicationService
      EVENT_TYPE = :ticket_epic_stalled

      def initialize(stall:)
        @stall = stall
        @epic = stall.epic
        @organization = @epic.project.organization
      end

      def call
        Result.ok(recipients.sum { |account| deliver_to(account) })
      end

      private

      # Only current members: someone who left the organization hears no more about its epics. And only
      # who still sees the epic's project (CYRA-1205), the same check as every other ticket notice.
      def recipients
        accounts = (@stall.waits.map(&:account) + [ @epic.assignee ]).compact.uniq
        members = Connections::Membership.where(organization_id: @organization.id, account_id: accounts.map(&:id))
                                         .pluck(:account_id).to_set
        Ticketing::Notifications::Audience.call(ticket: @epic, accounts: accounts.select { |account| members.include?(account.id) })
      end

      # An internal question is not news for a customer (CYRA-848): not even in the line of another ticket.
      def stall_for(account)
        return @stall if Connections::Membership.internal_actor?(account:, organization: @organization)

        @stall.with(waits: @stall.waits.reject(&:internal))
      end

      def deliver_to(account)
        stall = stall_for(account)
        return 0 if stall.waits.empty?

        preference = Alerting::Preference.for(account:, organization: @organization)
        content = I18n.with_locale(account.effective_locale) { Ticketing::Notifications::Content.stalled_epic(stall:) }
        args = { account:, ticket: @epic, organization: @organization, event_type: EVENT_TYPE, content: }

        count = Ticketing::Notifications::Deliver.in_app(**args, dedup_key: dedup_key(stall, account, "in_app")).ok? ? 1 : 0
        return count unless preference.source_enabled?(EVENT_TYPE)

        channels = preference.channels_for(EVENT_TYPE, connected_telegram: account.connected_telegram?)
        telegram = deliver_telegram(args, dedup_key(stall, account, "telegram"), channels[:telegram])
        count += 1 if telegram&.ok?
        return count if ::Notifications::Deliver.reached_by_telegram?(telegram) || !channels[:email][:deliver]

        email = Ticketing::Notifications::Deliver.email(**args, dedup_key: dedup_key(stall, account, "email"),
                                                                quiet: preference.quiet_now?, bucket: channels[:email][:bucket])
        count + (email.ok? ? 1 : 0)
      end

      def deliver_telegram(args, dedup_key, decision)
        return unless decision[:deliver]

        Ticketing::Notifications::Deliver.telegram(**args, dedup_key:, bucket: decision[:bucket])
      end

      def dedup_key(stall, account, via) = "epic_stalled:#{@epic.id}:#{stall.fingerprint}:#{account.id}:#{via}"
    end
  end
end
