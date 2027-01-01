# frozen_string_literal: true

# CYRA-1512 — the tables of the removed engine stay in the database one release longer than its classes. A spec that
# needs what an old run left on a ticket writes the row here, by SQL, and names no engine class. It leaves with them.
module OldEngineRows
  # An old run of the machines on `ticket`, stopped where `columns` say. Returns the id of its row.
  def leave_old_run(ticket, **columns)
    connection = ApplicationRecord.connection
    row = { id: SecureRandom.uuid, ticket_id: ticket.id, created_at: 1.day.ago, updated_at: 1.day.ago, **columns }
    connection.execute("INSERT INTO agents_workflows (#{row.keys.join(', ')}) " \
                       "VALUES (#{row.values.map { |value| connection.quote(value) }.join(', ')})")
    row.fetch(:id)
  end

  def old_run(id)
    connection = ApplicationRecord.connection
    connection.select_one("SELECT * FROM agents_workflows WHERE id = #{connection.quote(id)}")
  end

  # The columns the engine left on the tables that stay: their models ignore them.
  def store_old_values(record, **columns)
    connection = ApplicationRecord.connection
    values = columns.map { |column, value| "#{column} = #{connection.quote(value)}" }
    connection.execute("UPDATE #{record.class.table_name} SET #{values.join(', ')} WHERE id = #{connection.quote(record.id)}")
  end

  def old_values(record, *columns)
    connection = ApplicationRecord.connection
    connection.select_rows("SELECT #{columns.join(', ')} FROM #{record.class.table_name} " \
                           "WHERE id = #{connection.quote(record.id)}").first
  end
end

RSpec.configure { |config| config.include OldEngineRows }
