# frozen_string_literal: true

# PostgreSQL is the only clock for claims and deadlines: the Rails nodes may disagree on the time.
module DatabaseClock
  def self.current
    ApplicationRecord.connection.select_value("SELECT clock_timestamp()", "Database clock").in_time_zone
  end
end
