# frozen_string_literal: true

require "rails_helper"

RSpec.describe Accounts::Update do
  let(:account) { create(:account, name: "Original", email: "original@example.com") }

  context "with memberships in two organizations" do
    let!(:membership) { create(:membership, account: account) }
    let!(:other_membership) { create(:membership, account: account) }

    [ { name: "Changed" }, { handle: "changed" }, { name: "Changed", handle: "changed" } ].each do |attributes|
      %i[it en].each do |locale|
        it "rejects #{attributes.keys.join(" and ")} atomically in #{locale}" do
          original = account.attributes
          result = I18n.with_locale(locale) { described_class.call(account: account, attributes: attributes) }

          expect(result).to be_err
          expect(result.error.details.keys).to match_array(attributes.keys)
          expect(result.error.message).to eq(I18n.t("member.members.shared_identity_error", locale: locale))
          expect(account.reload.attributes).to eq(original)
          expect(other_membership.reload.account.attributes).to eq(original)
        end
      end
    end

    [ {}, { name: " Original " }, { handle: " ORIGINAL " }, { name: " Original ", handle: " ORIGINAL " } ].each do |attributes|
      it "accepts omitted or normalized equivalent fields: #{attributes.keys.join(", ")}" do
        account.update!(handle: "original")
        result = described_class.call(account: account, attributes: attributes)

        expect(result).to be_ok
        expect(account.reload).to have_attributes(name: "Original", handle: "original")
      end
    end

    it "accepts a name that differs only in letter case and keeps the stored one" do
      result = described_class.call(account: account, attributes: { name: "ORIGINAL", handle: account.handle.upcase })

      expect(result).to be_ok
      expect(account.reload.name).to eq("Original")
      expect(other_membership.reload.account.name).to eq("Original")
    end

    it "reports only the changed field when the other field is equivalent" do
      result = described_class.call(account: account, attributes: { name: " Original ", handle: "changed" })
      expect(result).to be_err
      expect(result.error.details.keys).to eq([ :handle ])
      expect(account.reload.name).to eq("Original")
    end

    it "allows service accounts to be renamed but still protects their email" do
      account.update!(kind: :service)
      result = described_class.call(account: account, attributes: { name: "Robot", handle: "robot" })
      expect(result).to be_ok
      expect(account.reload).to have_attributes(name: "Robot", handle: "robot")

      result = described_class.call(account: account, attributes: { name: "Other", email: "other@example.com" })
      expect(result).to be_err
      expect(account.reload).to have_attributes(name: "Robot", email: "original@example.com")
    end
  end

  it "rejects a recovery email change atomically" do
    result = described_class.call(account:, attributes: { email: "attacker@example.com", name: "Changed" })

    expect(result).to be_err
    expect(result.error.code).to eq("R422-ACCOUNT-001")
    expect(result.error.details[:email]).to be_present
    expect(account.reload).to have_attributes(name: "Original", email: "original@example.com")
  end

  it "rejects clearing the recovery email through string keys" do
    result = described_class.call(account:, attributes: { "email" => nil })

    expect(result).to be_err
    expect(account.reload.email).to eq("original@example.com")
  end

  it "accepts an unchanged normalized email from existing clients" do
    result = described_class.call(account:, attributes: { "email" => " ORIGINAL@example.com ", "name" => "Updated" })

    expect(result).to be_ok
    expect(account.reload).to have_attributes(name: "Updated", email: "original@example.com")
  end
end
