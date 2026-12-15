# frozen_string_literal: true

module Vulnerabilities
  module Osv
    # A fix belongs to the interval it closes, not to every earlier release (CYRA-1428).
    class FixedVersion < ApplicationService
      def initialize(affected:, ecosystem:, name:, version:)
        @affected = affected
        @ecosystem = ecosystem
        @name = name
        @version = version
      end

      def call
        return if @version.blank?

        affected_entries.flat_map do |entry|
          Array(entry["ranges"]).filter_map { |range| applicable_fix(Array(range["events"])) }
        end.min_by { |candidate| gem_version(candidate) }
      end

      private

      def affected_entries
        Array(@affected).map(&:deep_stringify_keys).select do |entry|
          package = entry["package"] || {}
          package["name"].to_s == @name.to_s && package["ecosystem"].to_s == @ecosystem.to_s
        end
      end

      def applicable_fix(events)
        # Some feeds omit the initial introduction. Never carry it past a closing event.
        introduced = "0"
        events.each do |event|
          if event.key?("introduced")
            introduced = event["introduced"]
          elsif event.key?("fixed")
            return event["fixed"] if covered?(introduced, event["fixed"])

            introduced = nil
          elsif event.key?("last_affected") || event.key?("limit")
            introduced = nil
          end
        end
        nil
      end

      def covered?(introduced, fixed)
        return false if introduced.blank? || fixed.blank?

        installed = gem_version(@version)
        (introduced == "0" || gem_version(introduced) <= installed) && installed < gem_version(fixed)
      rescue ArgumentError
        false
      end

      def gem_version(value) = Gem::Version.new(value.to_s)
    end
  end
end
