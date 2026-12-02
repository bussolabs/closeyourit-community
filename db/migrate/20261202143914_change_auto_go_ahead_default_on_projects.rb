# frozen_string_literal: true

# CYRA-1383 — the automatic go-ahead is born on: a person decides only on secrets, money and deleting data.
# Existing projects keep the value they have.
class ChangeAutoGoAheadDefaultOnProjects < ActiveRecord::Migration[8.1]
  def change
    change_column_default :projects, :auto_go_ahead_enabled, from: false, to: true
  end
end
