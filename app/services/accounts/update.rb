# frozen_string_literal: true

module Accounts
  # Organization membership editors can update display fields, never the global recovery identity.
  class Update < ApplicationService
    def initialize(account:, attributes:)
      @account = account
      @attributes = attributes.to_h.symbolize_keys
    end

    def call
      if @attributes.key?(:email) && @attributes[:email].to_s.strip.downcase != @account.email
        Rails.logger.warn("Member email change denied account_id=#{@account.id}")
        message = "The account email cannot be changed through organization membership management"
        return Result.err(AppError.new(message, code: "R422-ACCOUNT-001", details: { email: [ message ] }))
      end

      display_attributes = @attributes.slice(:name, :handle)
      if @account.shared_member_identity?
        restricted_fields = display_attributes.keys.reject { |field| same_identity?(field, display_attributes[field]) }
        if restricted_fields.any?
          message = I18n.t("member.members.shared_identity_error")
          details = restricted_fields.index_with { [ message ] }
          return Result.err(AppError.new(message, code: "R422-ACCOUNT-001", details: details))
        end

        # An equivalent value is not a change: the stored name stays as the person wrote it (CYRA-1202).
        display_attributes = {}
      end

      if @account.update(display_attributes)
        Result.ok(@account)
      else
        Result.err(AppError.new(
                     @account.errors.full_messages.to_sentence,
                     code: "R422-ACCOUNT-001",
                     details: @account.errors.to_hash
                   ))
      end
    end

    private

    # Spaces and letter case do not count, so a client that resends every field is not refused.
    def same_identity?(field, value)
      @account.class.normalize_value_for(field, value).to_s.casecmp?(@account.public_send(field).to_s)
    end
  end
end
