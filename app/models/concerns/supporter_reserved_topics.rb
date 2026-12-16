# frozen_string_literal: true

# CYAU-235 — the reserved topics an organization or a project adds for the supporter: one entry per line,
# trimmed, lowercased and without duplicates. Each entry is a word or, when it holds a slash, a code path.
# CYRA-1221 — two lists: `supporter_reserved_topics` always goes to a person, `supporter_guarded_topics` may be
# approved by the supporter with dedicated tests and a longer staging soak (Agents::Supporters::ReservedTopics).
module SupporterReservedTopics
  extend ActiveSupport::Concern

  MAX_ENTRIES = 200
  MAX_LENGTH = 100
  COLUMNS = %i[supporter_reserved_topics supporter_guarded_topics].freeze

  included do
    COLUMNS.each do |column|
      normalizes column, with: ->(value) { SupporterReservedTopics.clean(value).join("\n").presence }
    end
    validate :supporter_reserved_topics_fit
  end

  def self.clean(value) = value.to_s.lines.map { |line| line.strip.downcase }.reject(&:empty?).uniq

  def supporter_reserved_topic_list = SupporterReservedTopics.clean(supporter_reserved_topics)
  def supporter_guarded_topic_list = SupporterReservedTopics.clean(supporter_guarded_topics)

  private

  def supporter_reserved_topics_fit
    COLUMNS.each do |column|
      list = SupporterReservedTopics.clean(self[column])
      next if list.size <= MAX_ENTRIES && list.all? { |entry| entry.length <= MAX_LENGTH }

      errors.add(column, :too_long, count: MAX_LENGTH)
    end
  end
end
