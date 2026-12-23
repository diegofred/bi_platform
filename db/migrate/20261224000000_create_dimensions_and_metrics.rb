# S-02 — Semantic fields (plan §10.2/§10.3): dimensions and metrics are the
# vocabulary analysts define on top of a dataset's schema snapshot. Both are
# tenant-owned through their dataset (the organization is always derived
# server-side from the dataset, plan §6.3) and validated against the dataset's
# current schema snapshot by DataModeling::SchemaValidator (plan §18.4:
# nonexistent fields and incompatible types are rejected).
class CreateDimensionsAndMetrics < ActiveRecord::Migration[8.0]
  def change
    create_table :dimensions do |t|
      t.references :organization, null: false, foreign_key: true
      t.references :dataset, null: false, foreign_key: true
      t.string :name, null: false
      t.string :field_name, null: false
      t.string :data_type, null: false
      t.boolean :filterable, null: false, default: true
      t.boolean :groupable, null: false, default: true
      t.string :display_format
      t.integer :position, null: false, default: 0
      t.timestamps

      t.index [ :dataset_id, :name ], unique: true
    end

    create_table :metrics do |t|
      t.references :organization, null: false, foreign_key: true
      t.references :dataset, null: false, foreign_key: true
      t.string :name, null: false
      # A base metric carries field_name + aggregation; a calculated metric
      # carries a controlled-DSL expression instead (plan §10.3). Exactly one
      # of the two shapes is enforced at the model level.
      t.string :field_name
      t.string :aggregation
      t.text :expression
      t.string :format
      # Deactivation hides a metric from new queries without deleting the
      # row, so reports that already used it keep their history.
      t.boolean :is_active, null: false, default: true
      t.timestamps

      t.index [ :dataset_id, :name ], unique: true
    end
  end
end
