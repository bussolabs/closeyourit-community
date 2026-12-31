# frozen_string_literal: true

module Knowledge
  class RepositoryPolicy
    FILE = %r{(?<![\w/.-])(?:package\.json|composer\.json|README\.md|AGENTS\.md|CLAUDE\.md|Gemfile|Dockerfile|\.github/workflows/[\w.-]+\.ya?ml)(?![\w/-])}
    NEGATIVE = /\b(?:never|must not|do not|forbid(?:den)?|non (?:deve|usare|inserire|aggiungere|introdurre)|mai|vietato|evitare|senza)\b/i
    POSITIVE = /\b(?:must|require[sd]?|always|include|deve|obbligatori[oa]|sempre|inserire|usare)\b/i
    Rule = Data.define(:file, :value, :negative, :key) do
      def check(content)
        return negative ? "pass" : "fail" if content.nil?

        if key
          document = JSON.parse(content)
          return "unknown" unless document.is_a?(Hash)

          found = document.key?(value)
        else
          found = content.include?(value)
        end
        found == negative ? "fail" : "pass"
      rescue JSON::ParserError
        "unknown"
      end
    end

    def self.extract(text)
      text.lines.flat_map do |line|
        files = line.scan(FILE).uniq
        next [] unless files.one?
        next [] if line.match?(/\b(?:unless|except|if|se|tranne|salvo|eccetto)\b/i)

        negative = line.match?(NEGATIVE)
        next [] unless negative || line.match?(POSITIVE)

        values = line.scan(/[`"“]([^`"”\n]{1,120})[`"”]/).flatten - files
        if values.empty?
          match = line.match(%r{(?:contain|include|contenere|includere|introdurre|aggiungere|add|use|usare)\s+([\w@:/.-]+)(?:\s+(?:in|to|nel|nello)\s+\S+)?[.!]?\s*$}i)
          values = [ match[1].delete_suffix(".") ] if match
        end
        values = [ "packageManager" ] if values.empty? && line.match?(/\bpackageManager\b/)
        values.reject { |value| files.include?(value) }.map do |value|
          key = files.first.end_with?(".json") && value.match?(/\A[\w-]+\z/)
          Rule.new(files.first, value, negative, key)
        end
      end.uniq.first(20)
    end

    def initialize(repository)
      @repository = repository
    end

    def evaluate(rules)
      return [] unless @repository

      client = Github::Client.new
      args = [ @repository.github_installation_id, @repository.full_name ]
      tree = client.git_tree(*args, @repository.default_branch)
      return [] unless tree

      index = tree.fetch(:entries).index_by { |entry| entry["path"] }
      rules.map do |rule|
        entry = index[rule.file]
        next tree[:truncated] ? "unknown" : rule.check(nil) unless entry
        next "unknown" unless %w[100644 100755].include?(entry["mode"]) && entry["size"].to_i <= 512.kilobytes

        content = client.blob(*args, entry.fetch("sha"))&.force_encoding("UTF-8")
        content&.valid_encoding? ? rule.check(content) : "unknown"
      end
    rescue Github::Client::Error
      []
    end
  end
end
