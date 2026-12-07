# frozen_string_literal: true

module Member
  # The Changes tab of a ticket (CYRA-1135): the delivered files and where each review note sits.
  # A note goes next to its last line when that line is shown and the note was written on this code;
  # every other note (older code, file cut, GitHub not answering) is listed apart, never dropped.
  class ChangesTab
    attr_reader :delivery, :notes

    def initialize(delivery:, result:, notes:)
      @delivery = delivery
      @result = result
      @notes = notes
    end

    def available? = @result&.ok? || false

    def unavailable? = @result.present? && @result.err?

    def files = available? ? @result.value.files : []

    def truncated? = available? && @result.value.truncated

    def url = available? ? @result.value.url : delivery_url

    def notes_at(path, line) = placed.fetch([ path, line ], [])

    def loose_notes = notes.reject { |note| placed_ids.include?(note.id) }

    def outdated?(note) = note.outdated?(delivery&.head_sha)

    private

    def delivery_url
      "https://github.com/#{delivery.repository_full_name}/pull/#{delivery.number}/files" if delivery
    end

    def placed
      @placed ||= notes.reject { |note| outdated?(note) }
                       .select { |note| shown_lines.include?([ note.path, note.end_line ]) }
                       .group_by { |note| [ note.path, note.end_line ] }
    end

    def placed_ids = @placed_ids ||= placed.values.flatten.to_set(&:id)

    def shown_lines
      @shown_lines ||= files.flat_map do |file|
        file.lines.select(&:selectable?).map { |line| [ file.path, line.new_number ] }
      end.to_set
    end
  end
end
