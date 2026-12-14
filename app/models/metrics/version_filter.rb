# frozen_string_literal: true

module Metrics
  # CYRA-1423 — the app-version filter of a group's samples, read from `?app_version=`. A real version
  # travels as "v:<version>" and "not declared" as the reserved "none": no real version can collide with it.
  class VersionFilter
    PARAM = :app_version
    MISSING = "none"
    PREFIX = "v:"
    # Shortcuts in the versions panel; the selector below them lists every version.
    TOP = 10

    attr_reader :version

    # The value to put in a link for one version; nil = the samples without a version.
    def self.param_for(version) = version.nil? ? MISSING : "#{PREFIX}#{version}"

    def initialize(raw)
      raw = raw.is_a?(String) ? raw : ""
      @missing = raw == MISSING
      @version = raw.delete_prefix(PREFIX).presence if raw.start_with?(PREFIX)
    end

    def missing? = @missing
    def active? = missing? || !version.nil?
    def to_param = (self.class.param_for(version) if active?)

    def selected?(candidate) = active? && (candidate.nil? ? missing? : candidate == version)

    def apply(scope)
      return scope unless active?

      scope.where(Arel.sql(Sample::APP_VERSION_SQL).eq(version))
    end
  end
end
