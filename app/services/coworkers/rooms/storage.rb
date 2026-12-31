# frozen_string_literal: true

module Coworkers
  module Rooms
    # Request-bound storage permission. It never grants access to the Coworkers runtime.
    class Storage
      # Keep the audience nonce separate from web forms, even for an unpaired account.
      ROUTING = Data.define(:revision).new("storage-v1").freeze

      def self.for_request(request)
        return unless request.ssl? && Current.api_token.is_a?(Accounts::ApiToken)

        permission = new(Current.api_token)
        permission if permission.permits?(account: Current.account, organization: Current.organization)
      end

      def initialize(token)
        @token = token
        freeze
      end
      private_class_method :new

      def permits?(account:, organization:)
        return false unless account && organization && account == Current.account && account == Current.true_account
        return false unless Current.organization == organization && Current.api_token.equal?(@token)
        return false unless @token.account_id == account.id && @token.organization_id == organization.id && !@token.revoked? && !@token.expired?

        ENV["COWORKERS_CHAT_STORAGE_ENABLED"] == "true" &&
          ENV["COWORKERS_CHAT_STORAGE_ORGANIZATION_ID"] == organization.id &&
          account_ids.include?(account.id)
      end

      def account_ids
        ENV.fetch("COWORKERS_CHAT_STORAGE_ACCOUNT_IDS", "").split(",").map(&:strip).reject(&:empty?)
      end
    end
  end
end
