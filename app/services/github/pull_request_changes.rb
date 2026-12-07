# frozen_string_literal: true

module Github
  # CYRA-1135 — the changes of a delivered pull request, file by file and line by line, for the ticket's
  # Changes tab. Cached per head sha: the same code always gives the same changes, so the page asks
  # GitHub once per delivery. Large deliveries stop at MAX_FILES files and MAX_LINES lines, and say so.
  class PullRequestChanges < ApplicationService
    MAX_FILES = 100
    MAX_LINES = 3_000
    CACHE_TTL = 1.day
    HUNK_HEADER = /\A@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/

    Line = Data.define(:kind, :old_number, :new_number, :text) do
      def selectable? = new_number.present? && kind != "hunk"
    end
    FileChange = Data.define(:path, :status, :additions, :deletions, :lines, :omitted)
    Changes = Data.define(:files, :truncated, :url)

    def initialize(delivery:, client: nil)
      @delivery = delivery
      @client = client
    end

    def call
      repository = @delivery&.repository
      if repository.nil? || @delivery.head_sha.blank?
        message = I18n.t("member.tickets.changes.errors.no_repository")
        return Result.err(AppError.new(message, code: "R404-GITHUB-002", status: :not_found))
      end

      data = Rails.cache.fetch(cache_key, expires_in: CACHE_TTL) { build(repository) }
      Result.ok(changes_from(data))
    rescue Github::Client::Error => e
      Result.err(AppError.new(I18n.t("member.tickets.changes.errors.unreachable"), code: e.code, status: :bad_gateway))
    end

    private

    def client = @client ||= Github::Client.new

    def cache_key
      "github:pull_request_changes:v1:#{@delivery.repository_full_name}:#{@delivery.number}:#{@delivery.head_sha}"
    end

    # Plain hashes and arrays only: this is what the cache stores.
    def build(repository)
      listing = client.pull_request_files(repository.github_installation_id, @delivery.repository_full_name,
                                          @delivery.number, max_files: MAX_FILES)
      budget = MAX_LINES
      truncated = listing[:truncated]
      files = listing[:files].map do |file|
        lines = parse_patch(file["patch"].to_s)
        omitted = file["patch"].nil? || lines.size > budget
        truncated ||= lines.size > budget
        budget -= lines.size unless omitted
        { "path" => file["filename"].to_s, "status" => file["status"].to_s, "additions" => file["additions"].to_i,
          "deletions" => file["deletions"].to_i, "lines" => omitted ? [] : lines, "omitted" => omitted }
      end
      { "files" => files, "truncated" => truncated }
    end

    # One row per patch line: [kind, old number, new number, text]. Kinds: hunk, add, del, ctx.
    def parse_patch(patch)
      old_number = new_number = 0
      patch.each_line(chomp: true).filter_map do |raw|
        if (match = HUNK_HEADER.match(raw))
          old_number = match[1].to_i
          new_number = match[2].to_i
          [ "hunk", nil, nil, raw ]
        elsif raw.start_with?("+")
          new_number += 1
          [ "add", nil, new_number - 1, raw[1..] ]
        elsif raw.start_with?("-")
          old_number += 1
          [ "del", old_number - 1, nil, raw[1..] ]
        elsif raw.start_with?(" ")
          old_number += 1
          new_number += 1
          [ "ctx", old_number - 1, new_number - 1, raw[1..] ]
        end
      end
    end

    def changes_from(data)
      files = data.fetch("files").map do |file|
        FileChange.new(path: file["path"], status: file["status"], additions: file["additions"],
                       deletions: file["deletions"], omitted: file["omitted"],
                       lines: file["lines"].map { |kind, old, new, text| Line.new(kind:, old_number: old, new_number: new, text:) })
      end
      Changes.new(files:, truncated: data["truncated"],
                  url: "https://github.com/#{@delivery.repository_full_name}/pull/#{@delivery.number}/files")
    end
  end
end
