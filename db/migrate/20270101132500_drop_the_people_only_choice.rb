# frozen_string_literal: true

# CYRA-1512 — the choice "people only" of a ticket goes for good, with the mark of the pull requests opened by hand:
# the running release reads neither. Irreversible: approved by Alessio on 2027-01-01.
# Every step commits on its own and can be repeated. Indexes go with their columns.
class DropThePeopleOnlyChoice < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Busy tables: a step gives up after LOCK_TIMEOUT, leaves them free for PAUSE seconds and starts again.
  LOCK_TIMEOUT = "500ms"
  PAUSE = 2
  TRIES = 200

  COLUMNS = {
    ticketing_tickets: %i[agent_eligibility agent_eligibility_source agent_eligibility_reason
                          agent_eligibility_decided_at agent_eligibility_decided_by_id],
    github_pull_requests: %i[human_created]
  }.freeze

  def up
    execute "SET lock_timeout = '#{LOCK_TIMEOUT}'"
    # First and on its own: it is the only step that locks accounts too.
    stepping_aside { remove_foreign_key :ticketing_tickets, column: :agent_eligibility_decided_by_id, if_exists: true }
    COLUMNS.each do |table, columns|
      columns.each { |column| stepping_aside { remove_column table, column, if_exists: true } }
    end
    execute "RESET lock_timeout"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end

  private

  def stepping_aside
    tries ||= 0
    tries += 1
    yield
  rescue ActiveRecord::LockWaitTimeout, ActiveRecord::Deadlocked
    raise if tries >= TRIES

    say "the tables are busy, trying again in #{PAUSE} seconds"
    sleep PAUSE
    retry
  end
end
