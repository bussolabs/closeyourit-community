# frozen_string_literal: true

module Coworkers
  # What a Mac attests about one change: relative paths, digests and test counts, never contents.
  class FileProof < ApplicationRecord
    self.table_name = "coworkers_file_proofs"
    self.filter_attributes += %i[files]
    belongs_to :assignment, class_name: "Coworkers::Assignment"
    attr_readonly :assignment_id, :base_digest, :test_digest, :change_digest, :files, :examples, :failures

    KEYS = %w[base examples failures files test].freeze
    DIGEST = /\A[0-9a-f]{64}\z/
    LINES = 1..20_000
    EXAMPLES = 0..100_000

    # Returns nil unless the report is complete, inside the approved paths and consistent with its outcome.
    def self.build_from(evidence, writes:, outcome:)
      return unless evidence.is_a?(Hash) && evidence.keys.sort == KEYS && evidence.values_at("base", "test").all? { |v| digest?(v) }
      return unless counts?(*evidence.values_at("examples", "failures")) && files?(evidence["files"], writes)
      return if outcome == "passed" && !verified?(evidence)

      files = evidence["files"].sort_by { |file| file["path"] }
      new(base_digest: evidence["base"], test_digest: evidence["test"], files:, **evidence.slice("examples", "failures"),
          change_digest: Digest::SHA256.hexdigest(JSON.generate(files.map { |file| file.values_at("path", "digest") })))
    end

    def self.verified?(evidence)
      evidence["files"].any? && evidence["examples"].positive? && evidence["failures"].zero?
    end

    def self.counts?(examples, failures)
      [ examples, failures ].all? { |n| n.is_a?(Integer) && EXAMPLES.cover?(n) } && failures <= examples
    end

    def self.files?(files, writes)
      files.is_a?(Array) && files.all? { |file| file?(file, writes) } && files.uniq { |file| file["path"] }.size == files.size
    end

    def self.digest?(value) = value.is_a?(String) && DIGEST.match?(value)

    def self.file?(file, writes)
      file.is_a?(Hash) && file.keys.sort == %w[digest lines path] && writes.include?(file["path"]) &&
        digest?(file["digest"]) && file["lines"].is_a?(Integer) && LINES.cover?(file["lines"])
    end
    private_class_method :digest?, :file?, :files?, :counts?, :verified?

    def snapshot
      { "base" => base_digest, "test" => test_digest, "digest" => change_digest, "examples" => examples,
        "failures" => failures, "files" => files }
    end

    def matches?(evidence)
      evidence.is_a?(Hash) && snapshot.except("digest", "files") == evidence.except("files") &&
        evidence["files"].is_a?(Array) && files == evidence["files"].sort_by { |file| file.is_a?(Hash) ? file["path"].to_s : "" }
    end
  end
end
