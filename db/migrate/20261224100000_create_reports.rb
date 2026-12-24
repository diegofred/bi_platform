# R-01 — Reports (plan §7.4 reports, §12.3): the persisted, executable
# analysis unit. A report pins the dataset and the dataset version it was
# built against (§12.3 "Dataset y versión"), stores the Q-01 query
# definition and the visualization choice, and is runnable independently of
# any dashboard.
#
# Tenant rule (plan §6.3): the composite foreign key pins the report's
# dataset to the report's own organization at the database level, so a
# report referencing another org's dataset cannot exist even through a
# write that bypasses the model validations (T-04: "DB constraint where
# applicable").
class CreateReports < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  def change
    create_table :reports do |t|
      t.references :organization, null: false, foreign_key: true
      t.references :dataset, null: false, foreign_key: true
      t.string :name, null: false
      t.text :description
      t.jsonb :query_definition, null: false, default: {}
      t.string :visualization_type, null: false, default: "table"
      t.jsonb :visualization_options, null: false, default: {}
      t.string :status, null: false, default: "active"
      # §12.3 — the dataset version the report was built against, pinned
      # server-side at save (the model keeps it current on definition
      # changes).
      t.integer :dataset_version
      # Plan §7.4 carries created_by_id/updated_by_id; both are nullable (a
      # system context may persist a report) and always set by the
      # controller from the authenticated session — never from client input.
      t.references :created_by, foreign_key: { to_table: :users }
      t.references :updated_by, foreign_key: { to_table: :users }
      t.timestamps

      t.index [ :organization_id, :name ], name: "index_reports_on_organization_id_and_name"
    end

    # Executions become attributable to their report (Q-04 left report_id
    # nullable and unconstrained for exactly this migration). Existing rows
    # carry NULL there, so the constraint is satisfiable; the two-step
    # pattern keeps strong_migrations happy regardless.
    add_foreign_key :query_executions, :reports,
                    name: "fk_query_executions_report",
                    validate: false
    validate_foreign_key :query_executions, name: "fk_query_executions_report"

    # The composite tenant constraint (datasets(id, organization_id) is
    # already unique since S-03). The table was created empty in this
    # migration, so validation is instant.
    add_foreign_key :reports, :datasets,
                    column: [ :dataset_id, :organization_id ],
                    primary_key: [ :id, :organization_id ],
                    name: "fk_reports_dataset_same_org",
                    validate: false
    validate_foreign_key :reports, name: "fk_reports_dataset_same_org"
  end
end
