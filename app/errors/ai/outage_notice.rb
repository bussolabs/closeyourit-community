# frozen_string_literal: true

module Ai
  # The shared incident, rather than an individual request failure. CYRA-1281
  class OutageNotice < StandardError; end
end
