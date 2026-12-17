# frozen_string_literal: true

module Ticketing
  # CYRA-1438 — the stable tag that already carries a ticket's work, read on GitHub: the highest `vX.Y.Z`
  # tag of the project's repository whose history, since the ticket was created, has a commit naming the
  # ticket code. Returns { "tag", "sha" } or nil (no repository, no stable tag, no such commit, GitHub down).
  class StableRelease
    STABLE = Agents::Releases::NextVersion::STABLE

    def self.call(ticket:, client: nil) = new(ticket:, client:).call

    def initialize(ticket:, client: nil)
      @ticket = ticket
      @client = client
    end

    def call
      repository = @ticket.project.github_repository
      return nil if repository.nil?

      installation = repository.github_installation_id
      tag = highest_stable_tag(installation, repository.full_name)
      return nil if tag.nil?

      commit = client.commits(installation, repository.full_name, ref: tag, since: @ticket.created_at)
                     .find { |entry| entry["message"].match?(code_pattern) }
      commit && { "tag" => tag, "sha" => commit["sha"] }
    rescue ::Github::Client::Error
      nil
    end

    private

    def client = @client ||= ::Github::Client.new

    def highest_stable_tag(installation, repo)
      client.tags(installation, repo)
            .select { |name| STABLE.match?(name) }
            .max_by { |name| STABLE.match(name).captures.map(&:to_i) }
    end

    # CYUI-3 must not match CYUI-30.
    def code_pattern = /(?<![\w-])#{Regexp.escape(@ticket.code)}(?!\d)/
  end
end
