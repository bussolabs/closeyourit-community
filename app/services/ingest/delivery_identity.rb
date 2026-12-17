# frozen_string_literal: true

module Ingest
  # Preserve original positions, including skipped items, across retries.
  module DeliveryIdentity
    NAMESPACE = "1f6b8a52-4c3e-5d0a-9b7e-2a1d0c3f4e58"

    module_function

    def stamp(items, key:, format:, delivery_id:, project:)
      return items if delivery_id.blank?

      items.each_with_index do |item, index|
        next unless item.is_a?(Hash) && item[key].to_s.blank?

        item[key] = derive(delivery_id:, project:, index:, format:)
      end
    end

    def derive(delivery_id:, project:, index:, format:)
      name = [ project.id, delivery_id, index ].join(":")
      case format
      when :hex then OpenSSL::Digest::SHA256.hexdigest(name).first(32)
      when :uuid then Digest::UUID.uuid_v5(NAMESPACE, name)
      else raise ArgumentError, "unknown delivery id format: #{format.inspect}"
      end
    end
  end
end
