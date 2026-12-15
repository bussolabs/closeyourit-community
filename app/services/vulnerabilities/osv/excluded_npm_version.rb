# frozen_string_literal: true

module Vulnerabilities
  module Osv
    # GitHub sometimes supplies the end of an unsupported branch only in database_specific.
    # Preserve the alert and default to promotion on ambiguous or cached legacy data.
    class ExcludedNpmVersion < ApplicationService
      STABLE = /\A\d+\.\d+\.\d+\z/
      BOUND = /\A(<[=]?)\s*(\d+\.\d+\.\d+)\z/
      START = /\A(\d+\.\d+\.\d+)(?:-[0-9A-Za-z.-]+)?\z/

      def initialize(finding:)
        @finding = finding
      end

      def call
        return false unless @finding.package_ecosystem == "npm" && !@finding.fixable?
        return false unless @finding.advisory.osv_id.start_with?("GHSA-") && STABLE.match?(@finding.package_version)

        installed = Gem::Version.new(@finding.package_version)
        entries = Array(@finding.advisory.affected).select do |entry|
          entry.dig("package", "name") == @finding.package_name && entry.dig("package", "ecosystem") == "npm"
        end
        entries.any? && entries.all? { |entry| excluded?(entry["ranges"], installed) }
      end

      private

      def excluded?(ranges, installed)
        return false unless ranges.is_a?(Array) && ranges.size == 1 && ranges.first.is_a?(Hash)

        events = ranges.first["events"]
        return false unless events.is_a?(Array) && events.all?(Hash)
        return false unless events.size == 1 || (events.size == 2 && events.last.key?("fixed"))

        start = START.match(events.first["introduced"].to_s)
        return false unless start
        return true if installed < Gem::Version.new(start[1])

        bound = BOUND.match(ranges.first["upper_bound"].to_s)
        return false unless bound
        return false if events.last["fixed"] && !patched?(events.last["fixed"], installed)

        upper = Gem::Version.new(bound[2])
        bound[1] == "<" ? installed >= upper : installed > upper
      end

      def patched?(fixed, installed)
        STABLE.match?(fixed.to_s) && installed >= Gem::Version.new(fixed)
      end
    end
  end
end
