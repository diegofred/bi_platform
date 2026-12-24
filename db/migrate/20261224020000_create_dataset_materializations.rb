# S-04 — Materialization events (plan §7.3: "record materialization events"):
# one row per materialization attempt of a dataset, so the build/refresh
# history is queryable and a failed attempt is visible with a safe error
# (the same lifecycle discipline the ingestion batches follow, I-02).
class CreateDatasetMaterializations < ActiveRecord::Migration[8.0]
  def change
    create_table :dataset_materializations do |t|
      t.references :organization, null: false, foreign_key: true
      t.references :dataset, null: false, foreign_key: true
      t.integer :dataset_version, null: false
      t.string :status, null: false, default: "running"
      t.integer :records_written
      t.text :error
      t.datetime :started_at
      t.datetime :completed_at
      t.timestamps

      t.index [ :dataset_id, :created_at ], name: "index_dataset_materializations_on_dataset_and_time"
    end
  end
end
