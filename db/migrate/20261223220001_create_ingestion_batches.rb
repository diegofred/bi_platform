# I-02 — IngestionBatch lifecycle records (plan §7.2 ingestion_batches). The
# partial unique index on active (pending/running) rows per data table is the
# DB-level lock that rejects a second sync of the same table while one is
# running (plan §9.2 "locks against incompatible concurrent syncs").
class CreateIngestionBatches < ActiveRecord::Migration[8.0]
  def change
    create_table :ingestion_batches do |t|
      t.references :organization, null: false, foreign_key: true
      t.references :data_source, null: false, foreign_key: true
      t.references :data_table, null: false, foreign_key: true
      t.references :sync_job, null: false, foreign_key: true
      t.string :status, null: false, default: "pending"
      t.datetime :started_at
      t.datetime :completed_at
      t.jsonb :source_cursor, default: {}, null: false
      t.integer :records_read, default: 0, null: false
      t.integer :records_written, default: 0, null: false
      t.integer :records_rejected, default: 0, null: false
      t.string :checksum
      t.jsonb :error_details, default: {}, null: false
      t.timestamps

      t.index :data_table_id, unique: true, where: "status IN ('pending', 'running')",
              name: "index_ingestion_batches_on_active_data_table"
    end
  end
end
