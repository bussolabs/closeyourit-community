# frozen_string_literal: true

module Agents
  module Supporters
    # CYAU-235 — how risky a question or a plan is, from 1 to 10. Up to 8 the supporter may decide alone;
    # from 9 a person decides. The score only goes up: triage proposes it, the server raises it with fixed
    # rules that do not trust the model, and nothing lowers it again.
    module RiskScore
      RANGE = (1..10)
      AUTONOMOUS_MAX = 8
      RESERVED = 10
      SENSITIVE_PATH = 9
      # CYRA-1333 — the encrypted credentials: sensitive here, and a reserved topic too (ReservedTopics::BUILT_IN_PATHS).
      SECRET_PATHS = [ %r{\Aconfig/credentials} ].freeze
      # CYRA-1221 — access code and secrets: always a person (ReservedTopics, first list).
      ACCESS_PATHS = [
        %r{(\A|/)auth(/|_|\.|\z)}, %r{\Aconfig/credentials}, %r{\Aconfig/master\.key\z}, %r{\A\.kamal/secrets}
      ].freeze
      # CI and release pipeline files: the supporter may approve them, with dedicated tests and a longer soak.
      CI_PATHS = [ %r{\A\.github/}, %r{\A\.gitlab-ci}, %r{\A\.kamal/} ].freeze
      SENSITIVE_PATHS = (ACCESS_PATHS + CI_PATHS).freeze
      # CYRA-1197 — database, deploy and release files are never trivial, but what decides is the content the
      # supporter checked (an added column, a version bump), so the floor stays inside its range.
      ROUTINE_SENSITIVE_PATH = 7
      # CYRA-1221 — both on the second list: a data change that only adds, and the release files.
      DATA_PATHS = [ %r{\Adb/}, %r{(\A|/)migrations?/} ].freeze
      RELEASE_PATHS = [ %r{\Aconfig/deploy}, %r{(\A|/)deploy/}, %r{(\A|/)Dockerfile}i, %r{\Ascripts/release} ].freeze
      ROUTINE_SENSITIVE_PATHS = (DATA_PATHS + RELEASE_PATHS).freeze

      module_function

      # The score in force. An unreadable proposal counts as the highest risk.
      def resolve(previous:, proposed:, reserved: false, paths: [])
        scores = [ previous, readable(proposed) || RANGE.max ]
        scores << RESERVED if reserved
        scores << SENSITIVE_PATH if paths.any? { |path| sensitive?(path) }
        scores << ROUTINE_SENSITIVE_PATH if paths.any? { |path| sensitive?(path, ROUTINE_SENSITIVE_PATHS) }
        scores.compact.max
      end

      def autonomous?(score) = score.is_a?(Integer) && RANGE.cover?(score) && score <= AUTONOMOUS_MAX

      # The plan risk levels the score maps onto: the supporter approves up to medium.
      def risk_level(score)
        return "high" unless score.is_a?(Integer) && score <= AUTONOMOUS_MAX

        score <= 3 ? "low" : "medium"
      end

      def readable(score) = (score if score.is_a?(Integer) && RANGE.cover?(score))

      def sensitive?(path, patterns = SENSITIVE_PATHS)
        clean = path.to_s.delete_prefix("./").delete_prefix("/")
        patterns.any? { |pattern| clean.match?(pattern) }
      end
    end
  end
end
