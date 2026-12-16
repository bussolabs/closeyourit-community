# frozen_string_literal: true

module Alerting
  class ErrorEmailEntry < ApplicationRecord
    self.table_name = "alerting_error_email_entries"

    belongs_to :window, class_name: "Alerting::ErrorEmailWindow", inverse_of: :entries
    belongs_to :group, class_name: "Errors::Group"
  end
end
