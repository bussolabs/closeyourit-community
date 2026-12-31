# frozen_string_literal: true

module Coworkers
  module Rooms
    # The message primary key is the signed form nonce. Content equality alone never implies a retry.
    class Audience
      attr_reader :ids, :revision, :expires_at, :people

      def initialize(account:, organization:, entry:, routing:)
        @ids = []
        @people = [ account ]
        if entry.team?
          members = Connections::CoworkerMembership.internal(organization).select(:id)
          links = Connections::CoworkerMembership.where(team_id: entry.team_id, membership_id: members)
                                                .preload(:account).order(:id).to_a
          @ids = links.map(&:id)
          @people = links.map(&:account)
          raise ActiveRecord::RecordNotFound unless @ids.include?(entry.team_membership_id)
        end
        parts = [ account.id, organization.id, entry.membership_id, entry.team_membership_id, entry.identity, entry.title, @ids ]
        @revision = Digest::SHA256.hexdigest(JSON.generate(parts << routing.revision))
        @expires_at = 8.hours.from_now
      end

      def token
        verifier.generate(SecureRandom.uuid, purpose: revision, expires_at:)
      end

      def message_id(token)
        verifier.verified(token, purpose: revision) if token.is_a?(String)
      end

      private

      def verifier = Rails.application.message_verifier(:coworker_room_submission)
    end
  end
end
