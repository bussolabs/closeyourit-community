# frozen_string_literal: true

class CreateCoworkersTeams < ActiveRecord::Migration[8.1]
  def change
    create_table :coworkers_teams, id: :uuid do |t|
      t.timestamps
      t.references :created_by, type: :uuid, null: false, foreign_key: { to_table: :accounts }
      t.references :organization, type: :uuid, null: false, foreign_key: true
      t.string :name, null: false
      t.index [ :organization_id, :name ], unique: true
    end

    # A new role never replaces a personal Puck or changes a single-project assignment.
    add_reference :coworkers_puckies, :team, type: :uuid, foreign_key: { to_table: :coworkers_teams }
    add_column :coworkers_puckies, :role_enabled, :boolean
    remove_check_constraint :coworkers_puckies, "visibility = 'personal' OR project_id IS NOT NULL",
                            name: "coworkers_puckies_team_has_project"
    add_check_constraint :coworkers_puckies, <<~SQL.squish, name: "coworkers_puckies_assignment"
      (team_id IS NULL AND role_enabled IS NULL AND (visibility = 'personal' OR project_id IS NOT NULL))
      OR (team_id IS NOT NULL AND visibility = 'team' AND project_id IS NULL AND role_enabled IS NOT NULL)
    SQL

    # Reference membership and link identities so rejoining cannot revive an earlier grant.
    create_table :connections_coworker_memberships, id: :uuid do |t|
      t.timestamps
      t.references :team, type: :uuid, null: false, foreign_key: { to_table: :coworkers_teams, on_delete: :cascade }
      t.references :membership, type: :uuid, null: false, foreign_key: { to_table: :connections_memberships, on_delete: :cascade }
      t.index [ :team_id, :membership_id ], unique: true
    end

    create_table :connections_coworker_projects, id: :uuid do |t|
      t.timestamps
      t.references :team, type: :uuid, null: false, foreign_key: { to_table: :coworkers_teams, on_delete: :cascade }
      t.references :project, type: :uuid, null: false, foreign_key: { on_delete: :cascade }
      t.index [ :team_id, :project_id ], unique: true
    end

    create_table :connections_puck_projects, id: :uuid do |t|
      t.timestamps
      t.references :puck, type: :uuid, null: false, foreign_key: { to_table: :coworkers_puckies, on_delete: :cascade }
      t.references :team_project, type: :uuid, null: false, foreign_key: { to_table: :connections_coworker_projects, on_delete: :cascade }
      t.index [ :puck_id, :team_project_id ], unique: true
    end
  end
end
