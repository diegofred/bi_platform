# S-01 — Datasets (plan §7.3): the versioned modeling unit built on top of
# ingested analytics tables. `definition` JSONB carries the modeling contract
# (source tables now; dimensions/metrics/joins arrive with S-02/S-03),
# `current_version` points at the newest immutable DatasetVersion.
class CreateDatasets < ActiveRecord::Migration[8.0]
  def change
    create_table :datasets do |t|
      t.references :organization, null: false, foreign_key: true
      t.string :name, null: false
      t.string :slug, null: false
      t.text :description
      t.jsonb :definition, default: {}, null: false
      t.string :materialization_strategy, null: false, default: "materialized_table"
      t.integer :refresh_interval
      t.string :status, null: false, default: "draft"
      t.integer :current_version, null: false, default: 0
      t.timestamps

      t.index [ :organization_id, :slug ], unique: true
    end
  end
end
