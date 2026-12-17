class CreateSesEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :ses_events, id: :uuid do |t|
      t.uuid :notification_id, null: false, index: { unique: true }
      t.string :message_id, null: false, limit: 128, index: true
      t.string :outcome, null: false, limit: 24
      t.string :reason, limit: 48
      t.datetime :occurred_at, null: false, index: true
      t.timestamps
    end
  end
end
