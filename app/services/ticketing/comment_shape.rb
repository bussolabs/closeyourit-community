# frozen_string_literal: true

module Ticketing
  # Che cos'è, davvero, un commento storico (CYRA-222). Serve alla compattazione: un resoconto va
  # spostato in una versione del resoconto, una domanda di chiarimento no (le domande hanno già casa
  # nelle righe di primo livello, duplicarle sarebbe rumore), un commento già corto non si tocca.
  #
  # PORO puro e senza scritture: è la decisione più delicata della migrazione — classificare male
  # significa spostare nel posto sbagliato il testo di qualcuno — quindi deve essere testabile da
  # sola, senza far girare né il job né il rake.
  class CommentShape < ApplicationService
    # Every question ever posted as a long comment carries this marker: since CYRA-221 the questions live in
    # their own rows. Nothing writes it any more, but this service classifies HISTORICAL comments.
    #
    # NON è il regex di Ticketing::Comment#automation_generated? (`closeyourit-automation:`), che marca
    # tutt'altro: confonderli classificherebbe come domanda un resoconto marcato dall'automazione.
    QUESTION_MARKER = %r{<!--\s*closeyourit-autopilot:waiting:v1}i

    def initialize(comment:)
      @comment = comment
    end

    def call
      return :short if @comment.body.to_s.length <= Ticketing::Constants::COMMENT_MAX_CHARS
      return :question if @comment.body.to_s.match?(QUESTION_MARKER)

      :report
    end
  end
end
