# frozen_string_literal: true

module Servers
  # Reads the apt-get upgrade output the agent sends back (always in English) and finds the updates
  # left behind and the summary counts. Anything it does not recognise is reported as unknown. CYRA-1468
  class UpgradeReport
    # Both the classic apt 2 wording and the apt 3 one: each header opens an indented package list.
    HELD_BACK_HEADERS = [
      "The following packages have been kept back:",
      "The following upgrades have been deferred due to phasing:",
      "Not upgrading:",
      "Not upgrading yet due to phasing:"
    ].freeze
    CLASSIC_SUMMARY = /^(\d+) upgraded, \d+ newly installed, \d+ to remove and (\d+) not upgraded\.?$/
    APT3_SUMMARY = /Upgrading: (\d+), Installing: \d+, Removing: \d+, Not Upgrading: (\d+)/
    PACKAGE_NAME = /\A[a-z0-9][a-z0-9+.:-]*\z/

    attr_reader :held_back, :upgraded_count, :not_upgraded_count

    def initialize(output)
      lines = output.to_s.lines.map { |line| line.chomp.rstrip }
      @held_back = parse_held_back(lines)
      @upgraded_count, @not_upgraded_count = parse_summary(lines)
    end

    # Partial only when both the package names and the summary survived: a cut output claims nothing.
    def partial? = held_back.any? && !not_upgraded_count.nil? && not_upgraded_count.positive?

    def nothing_installed? = partial? && upgraded_count.zero?

    # The summary count wins over the names: phasing can count packages the lists do not repeat.
    def held_back_count = [ not_upgraded_count.to_i, held_back.size ].max

    # Updates counted in the summary whose names the output does not list, so the page can say so.
    def unnamed_held_back_count = held_back_count - held_back.size

    private

    def parse_held_back(lines)
      names = []
      collecting = false
      lines.each do |line|
        if HELD_BACK_HEADERS.include?(line.strip)
          collecting = true
        elsif collecting && line.start_with?(" ") && line.strip.present?
          names.concat(package_names(line))
        else
          collecting = false
        end
      end
      names.uniq
    end

    # apt 3 may append versions in parentheses; only bare package names are kept.
    def package_names(line)
      line.gsub(/\([^)]*\)/, " ").split.grep(PACKAGE_NAME)
    end

    def parse_summary(lines)
      lines.reverse_each do |line|
        match = line.match(CLASSIC_SUMMARY) || line.match(APT3_SUMMARY)
        return [ match[1].to_i, match[2].to_i ] if match
      end
      [ nil, nil ]
    end
  end
end
