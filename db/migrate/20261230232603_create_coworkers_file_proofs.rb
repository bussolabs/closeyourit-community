# frozen_string_literal: true

class CreateCoworkersFileProofs < ActiveRecord::Migration[8.1]
  def change
    create_table :coworkers_file_proofs, id: :uuid do |t|
      t.uuid :assignment_id, null: false
      # Digests and relative paths only. The content and the diff never leave the Mac.
      t.string :base_digest, :test_digest, :change_digest, null: false
      t.jsonb :files, null: false, default: []
      t.integer :examples, :failures, null: false
      t.timestamps
      t.index :assignment_id, unique: true
      t.check_constraint "examples >= 0 AND failures BETWEEN 0 AND examples", name: "file_proof_counts"
      t.check_constraint "jsonb_typeof(files) = 'array'", name: "file_proof_files"
    end
    add_foreign_key :coworkers_file_proofs, :coworkers_assignments, column: :assignment_id
  end
end
