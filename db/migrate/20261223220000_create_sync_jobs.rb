# I-02 — SyncJob lifecycle records (plan §7.2 sync_jobs). The partial unique
# index on active (pending/running) rows per data source is the DB-level lock
# that rejects a second sync of the same source while one is running.
class CreateSyncJobs < ActiveRecord::Migration[8.0]
  def change
    create_table :sync_jobs do |t|
      t.references :organization, null: false, foreign_key: true
      t.references :data_source, null: false, foreign_key: true
      t.string :status, null: false, default: "pending"
      t.datetime :started_at
      t.datetime :completed_at
      t.integer :records_read, default: 0, null: false
      t.integer :records_written, default: 0, null: false
      t.integer :records_rejected, default: 0, null: false
      t.text :error_summary
      t.jsonb :metadata, default: {}, null: false
      t.timestamps

      t.index :data_source_id, unique: true, where: "status IN ('pending', 'running')",
              name: "index_sync_jobs_on_active_data_source"
    end
  end
end
