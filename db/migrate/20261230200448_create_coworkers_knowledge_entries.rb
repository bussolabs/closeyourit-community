# frozen_string_literal: true

class CreateCoworkersKnowledgeEntries < ActiveRecord::Migration[8.1]
  def change
    create_table :coworkers_knowledge_entries, id: :uuid do |t|
      # Historical IDs never follow replacement grants, authors or links.
      t.uuid :organization_id, :team_id, :topic_id, :author_id, :author_membership_id, null: false
      t.uuid :project_id, :team_project_id, :previous_id, :author_puck_id, :source_run_id, :reviewer_id, :retired_by_id
      t.string :author_name, :title, :source, null: false
      t.text :body, null: false
      t.string :status, null: false, default: "pending"
      t.string :reviewer_name
      t.datetime :reviewed_at, :retired_at
      t.integer :version, null: false
      t.timestamps
      t.index %i[team_id team_project_id status created_at], name: "knowledge_room_scope"
      t.index %i[topic_id version], unique: true
      t.index %i[topic_id status], unique: true, where: "status IN ('pending', 'active')", name: "knowledge_current"
      t.check_constraint "(project_id IS NULL) = (team_project_id IS NULL)", name: "knowledge_project"
      t.check_constraint "(author_puck_id IS NULL) = (source_run_id IS NULL)", name: "knowledge_origin"
      t.check_constraint "version > 0 AND (version = 1) = (previous_id IS NULL)", name: "knowledge_revision"
      t.check_constraint <<~SQL.squish, name: "knowledge_review"
        (status = 'pending' AND reviewer_id IS NULL AND reviewer_name IS NULL AND reviewed_at IS NULL)
        OR (status IN ('active', 'rejected', 'superseded', 'retired')
            AND reviewer_id IS NOT NULL AND reviewer_name IS NOT NULL AND reviewed_at IS NOT NULL)
      SQL
      t.check_constraint "(status = 'retired') = (retired_by_id IS NOT NULL) AND (retired_by_id IS NULL) = (retired_at IS NULL)",
                         name: "knowledge_retirement"
    end

    reversible do |direction|
      direction.down do
        if select_value("SELECT 1 FROM coworkers_knowledge_entries LIMIT 1")
          raise ActiveRecord::IrreversibleMigration, "Preserve the decision history before rollback"
        end
      end
    end
  end
end
