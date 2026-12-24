# Q-04 — Execution records (plan §7.5 query_executions): one row per query
# attempt the Executor makes, success or failure, so limits, timeouts and
# authorization denials are auditable (plan §11.4 "auditar consultas
# técnicas"). report_id is nullable and carries no foreign key yet — the
# Report model lands in R-01, which will add the constraint.
class CreateQueryExecutions < ActiveRecord::Migration[8.0]
  def change
    create_table :query_executions do |t|
      t.references :organization, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.references :dataset, null: false, foreign_key: true
      t.bigint :report_id
      t.string :status, null: false
      t.datetime :started_at, null: false
      t.datetime :completed_at
      t.integer :duration_ms
      t.integer :rows_returned
      t.boolean :cache_hit, null: false, default: false
      t.string :error_code
      t.jsonb :metadata, null: false, default: {}
      t.timestamps

      t.index [ :status ], name: "index_query_executions_on_status"
      t.index [ :started_at ], name: "index_query_executions_on_started_at"
    end
    add_index :query_executions, :report_id
  end
end
