# frozen_string_literal: true

module Agents
  module Staging
    # CYRA-1453 — puts back on staging the work an older release took away. A stable release goes through staging
    # too: cut from older code, it removes the trial versions still waiting, and nobody publishes them again.
    #
    # A new trial tag is created on the commit of the newest trial version that holds the work, once for each
    # replacing run. The wait keeps its rule: it starts again when staging holds the work.
    class Republish < ApplicationService
      BETA = /\A(v\d+\.\d+\.\d+)-beta\.(\d+)\z/
      REMEMBERED_FOR = 7.days

      def initialize(repository:, client:, replaced_by:, contains:)
        @repository = repository
        @client = client
        @replaced_by = replaced_by
        @contains = contains
      end

      def call
        # Several works replaced by the same run share one new release.
        return Result.ok(nil) unless Rails.cache.write(key, true, unless_exist: true, expires_in: REMEMBERED_FOR)

        Result.ok(publish)
      rescue Github::Client::Error => e
        Rails.cache.delete(key)
        Result.err(AppError.new("The trial version could not be published again", code: "R409-WORKFLOW-008",
                                status: :conflict, details: { github: e.code }))
      end

      private

      def key = "staging:republished:#{@repository.id}:#{@replaced_by}"

      def publish
        tags = @client.tags(@repository.github_installation_id, @repository.full_name)
        tag, commit = newest_with_work(tags)
        return if tag.nil?

        base = tag[BETA, 1]
        version = "#{base}-beta.#{Releases::NextVersion.highest_beta(tags, base) + 1}"
        @client.create_ref(@repository.github_installation_id, @repository.full_name, "refs/tags/#{version}", commit)
        version
      end

      def newest_with_work(tags)
        stable = tags.grep(Releases::NextVersion::STABLE).map { |tag| Gem::Version.new(tag.delete_prefix("v")) }.max
        trials = tags.grep(BETA).sort_by { |tag| order(tag) }.reverse
        trials = trials.take_while { |tag| stable.nil? || order(tag).first > stable }
        trials.each do |tag|
          commit = @client.tag_commit(@repository.github_installation_id, @repository.full_name, tag)
          return [ tag, commit ] if commit && @contains.call(commit)
        end
        nil
      end

      def order(tag)
        base, number = BETA.match(tag).captures
        [ Gem::Version.new(base.delete_prefix("v")), number.to_i ]
      end
    end
  end
end
