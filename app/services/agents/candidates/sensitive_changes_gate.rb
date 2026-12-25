# frozen_string_literal: true

module Agents
  module Candidates
    # CYRA-1457 — a delivery that skipped the plan (Plans::CodeFirst) is judged on its finished code: a person
    # decides when it changes money, access or secrets, or deletes data. It reads the files and, for the database,
    # the lines added to its migrations: never the words of the ticket. A change that only adds to the database, or
    # touches CI and release files, moves on with the longer wait on staging, as it does with a judged plan.
    class SensitiveChangesGate < DeliveryGate
      ACTION_STOPPED = "delivery_sensitive_stopped"
      MAX_FILES = 300
      SCHEMA = "db/schema.rb"
      # Files that show data and cannot change it.
      DISPLAY_PATHS = [ %r{\Aapp/views/}, %r{\Aconfig/locales/} ].freeze
      # What a migration or a task can delete without the words ReservedTopics knows.
      DESTRUCTIVE = /\bt\.remove\b|\bremove_columns\b|\bdelete\s+from\b|\bdrop\s+(?:table|column)\b/i

      def stops?
        return false unless Agents::Plans::CodeFirst.taken?(@workflow)

        verdict = read_verdict
        record_event!(ACTION_STOPPED, verdict.except(:guarded)) if verdict[:reasons].any?
        return true if verdict[:reasons].any?

        extend_wait! if verdict[:guarded]
        false
      end

      private

      def mode = ScopeCheck::MODE_ON
      def client = @client ||= Github::Client.new

      # A list or a migration that cannot be read is not a clean one.
      def read_verdict
        read = client.pull_request_files(@candidate.repository.github_installation_id,
                                         @candidate.repository_full_name, @candidate.number, max_files: MAX_FILES)
        files = read[:files].reject { |file| test?(file["filename"].to_s) }
        return stopped("files_unknown") if read[:truncated]

        unread = files.select { |file| data?(file) && file["status"] != "removed" && file["patch"].nil? }
        return stopped("files_unknown", names(unread)) if unread.any?

        judge(files)
      rescue Github::Client::Error
        stopped("files_unknown")
      end

      def judge(files)
        data = files.select { |file| data?(file) }
        tiers = topics.classify(text: "", paths: touched(files), actions: data.map { |file| added(file) }.join("\n"),
                                declarations: [])
        person = tiers.person.reject { |entry| entry.topic == "money" && display?(entry.value) }
        reasons = person.map { |entry| entry.topic || "reserved" }
        reasons << "data_deletion" if data.any? { |file| added(file).match?(DESTRUCTIVE) }
        return { reasons: [], files: [], guarded: tiers.guarded.any? } if reasons.empty?

        values = person.map(&:value)
        # A deletion is found by its words: the files that carry it are the migrations.
        hit = touched(files).select { |path| values.include?(path.downcase) }
        hit |= names(data) if reasons.include?("data_deletion")
        stopped(reasons.uniq, hit)
      end

      # A renamed file counts under both names.
      def touched(files) = files.flat_map { |file| file.values_at("filename", "previous_filename") }.compact.uniq

      def stopped(reasons, files = []) = { reasons: Array(reasons), files: files.first(ScopeCheck::LISTED_MAX), guarded: false }

      def extend_wait!
        hours = [ @workflow.guarded_hold_hours.to_i, Agents::Workflows::ProductionHold::GUARDED_EXTRA_HOURS ].max
        @workflow.update!(guarded_hold_hours: hours)
      end

      def topics = Agents::Supporters::ReservedTopics.new(organization: @workflow.organization, project:)
      def names(files) = files.map { |file| file["filename"].to_s }
      def test?(path) = ScopeCheck::TEST_PATHS.any? { |pattern| path.match?(pattern) }
      def display?(path) = DISPLAY_PATHS.any? { |pattern| path.match?(pattern) }

      def data?(file)
        path = file["filename"].to_s
        path != SCHEMA && (path.start_with?("lib/tasks/") || ScopeCheck::DATA_PATHS.any? { |pattern| path.match?(pattern) })
      end

      # The added lines that run going forward: the way back of a migration removes what it added.
      def added(file)
        file["patch"].to_s.lines.select { |line| line.start_with?("+") }.map { |line| line.delete_prefix("+") }
                     .join.split(/^\s*def (?:self\.)?down\b/).first.to_s
      end
    end
  end
end
