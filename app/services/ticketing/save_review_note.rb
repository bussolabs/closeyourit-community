# frozen_string_literal: true

module Ticketing
  # Writes a note on delivered lines (CYRA-1135). A new note takes its code version from the delivery
  # the Changes tab shows; an edit changes only the text, and the model puts it back among the unsent.
  class SaveReviewNote < ApplicationService
    def initialize(ticket:, author:, params:, note: nil)
      @ticket = ticket
      @author = author
      @params = params
      @note = note
    end

    def call
      @note ||= build_note
      return no_delivery if @note.nil?

      @note.body = @params[:body]
      return Result.ok(@note) if @note.save

      message = @note.errors.full_messages.to_sentence
      Result.err(AppError.new(message, code: "R422-TICKET-033", details: @note.errors.to_hash))
    end

    private

    # A drag can end above where it started: the range is stored top to bottom.
    def build_note
      delivery = @ticket.agent_workflow&.latest_delivery
      return nil if delivery.nil?

      start_line, end_line = [ @params[:start_line], @params[:end_line].presence || @params[:start_line] ].map(&:to_i).sort
      @ticket.review_notes.build(author: @author, head_sha: delivery.head_sha, path: @params[:path],
                                 start_line:, end_line:)
    end

    def no_delivery
      Result.err(AppError.new(I18n.t("member.tickets.changes.errors.no_delivery"), code: "R422-TICKET-034"))
    end
  end
end
