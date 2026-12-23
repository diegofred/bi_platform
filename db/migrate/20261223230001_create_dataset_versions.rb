# S-01 — Immutable definition snapshots (plan §7.3 dataset_versions). Every
# definition change appends a row; old rows are never updated, so each
# version is the reproducibility contract the Query Engine resolves against.
class CreateDatasetVersions < ActiveRecord::Migration[8.0]
  def change
    create_table :dataset_versions do |t|
      t.references :organization, null: false, foreign_key: true
      t.references :dataset, null: false, foreign_key: true
      t.integer :version, null: false
      t.jsonb :definition_snapshot, default: {}, null: false
      t.jsonb :schema_snapshot, default: {}, null: false
      t.references :created_by, null: true, foreign_key: { to_table: :users }
      t.timestamps

      t.index [ :dataset_id, :version ], unique: true
    end
  end
end
