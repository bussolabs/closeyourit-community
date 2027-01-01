# frozen_string_literal: true

module Github
  # CYRA-1135 — the changes of a ticket's pull request, file by file and line by line, for its Changes
  # tab. Cached per head sha: the same code always gives the same changes, so the page asks GitHub once
  # per version. Large pull requests stop at MAX_FILES files and MAX_LINES lines, and say so.
  class PullRequestChanges < ApplicationService
    MAX_FILES = 100
    MAX_LINES = 3_000
    CACHE_TTL = 1.day
    HUNK_HEADER = /\A@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/

    Line = Data.define(:kind, :old_number, :new_number, :text)
    FileChange = Data.define(:path, :status, :additions, :deletions, :lines, :omitted)
    Changes = Data.define(:files, :truncated)

    def initialize(pull_request:, client: nil)
      @pull_request = pull_request
      @client = client
    end

    def call
      # An old pull request may have no head sha yet: without it a kept answer could be of older code.
      data = @pull_request.head_sha.present? ? Rails.cache.fetch(cache_key, expires_in: CACHE_TTL) { build } : build
      Result.ok(changes_from(data))
    rescue Github::Client::Error => e
      Result.err(AppError.new(I18n.t("member.tickets.changes.errors.unreachable"), code: e.code, status: :bad_gateway))
    end

    private

    def client = @client ||= Github::Client.new

    def repository = @pull_request.repository

    def cache_key
      "github:pull_request_changes:v1:#{repository.full_name}:#{@pull_request.number}:#{@pull_request.head_sha}"
    end

    # Plain hashes and arrays only: this is what the cache stores.
    def build
      listing = client.pull_request_files(repository.github_installation_id, repository.full_name,
                                          @pull_request.number, max_files: MAX_FILES)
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
      Changes.new(files:, truncated: data["truncated"])
    end
  end
end
