# frozen_string_literal: true

class PersonalActionSource < ApplicationRecord
  PROVIDERS = %w[gmail calendar plaud].freeze
  belongs_to :membership, class_name: "Connections::Membership"
  validates :provider, inclusion: { in: PROVIDERS }
  encrypts :authorization, :previews
  self.filter_attributes += %i[authorization previews]

  def items = JSON.parse(previews || "{}")
  def credentials = JSON.parse(authorization || "{}")

  def record(items)
    original = authorization
    with_lock do
      return if authorization != original


      update!(previews: self.items.merge(items) { |_id, prior, _current| prior }.to_a.last(100).to_h.to_json, synced_at: Time.current, failed: false)
    end
  end
end
