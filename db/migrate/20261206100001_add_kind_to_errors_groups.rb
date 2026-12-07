# frozen_string_literal: true

# CYRA-1143 — what kind of problem a group is: an error (0) or an app hang (1). A constant default
# is a metadata-only change in Postgres: the busy table is not rewritten, existing groups stay errors.
class AddKindToErrorsGroups < ActiveRecord::Migration[8.1]
  def change
    add_column :errors_groups, :kind, :integer, default: 0, null: false,
               comment: "Errore (0) o blocco dell'app (1): deciso dal primo evento del gruppo"
  end
end
