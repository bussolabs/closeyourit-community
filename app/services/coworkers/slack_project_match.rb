module Coworkers
  # The projects a Slack conversation points at (CYRA-1157): repository links first, then keys and names.
  # The caller passes only the projects the person sees, so nothing else can be matched.
  module SlackProjectMatch
    REPOSITORY = %r{github\.com/([\w.-]+/[\w.-]+)}i
    MIN_NAME = 3

    def self.call(projects:, text:)
      text = text.to_s
      linked = by_repository(projects, text)
      return linked if linked.any?

      projects.select { |project| named?(project, text) }
    end

    def self.by_repository(projects, text)
      names = text.scan(REPOSITORY).map { |(name)| name.sub(/\.+\z/, "").delete_suffix(".git").downcase }.uniq
      projects.select { |project| names.include?(project.github_repository&.full_name.to_s.downcase) }
    end

    # A key counts only as written (upper case, "CYRA" or "CYRA-12"); a name in any case, as a whole word.
    def self.named?(project, text)
      return true if text.match?(/(?<![A-Za-z0-9])#{Regexp.escape(project.key)}(?![A-Za-z0-9])/)

      name = project.name.to_s.strip
      name.length >= MIN_NAME && text.match?(/(?<![[:alnum:]])#{Regexp.escape(name)}(?![[:alnum:]])/i)
    end
  end
end
