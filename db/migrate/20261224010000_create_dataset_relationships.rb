# S-03 — Dataset relationships (plan §7.3 dataset_relationships): the
# validated join contract the Query Engine enforces (Q-02). Relationships
# are tenant-owned through their source dataset; the composite foreign keys
# pin both endpoints to the same organization at the database level, so a
# cross-tenant relationship cannot exist even through a write that bypasses
# the model validations (T-04: "DB constraint where applicable").
class CreateDatasetRelationships < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  def change
    create_table :dataset_relationships do |t|
      t.references :organization, null: false, foreign_key: true
      t.references :dataset, null: false, foreign_key: true
      t.references :related_dataset, null: false, foreign_key: { to_table: :datasets }
      # The MVP supports only key-based joins (plan §10.3: no arbitrary SQL
      # in the modeling surface); expression-based relationships are
      # post-MVP, so the type is an allowlist of one.
      t.string :relationship_type, null: false, default: "foreign_key"
      t.string :source_key, null: false
      t.string :target_key, null: false
      t.string :cardinality, null: false
      t.string :status, null: false, default: "active"
      t.timestamps

      t.index [ :dataset_id, :related_dataset_id, :source_key, :target_key ],
              unique: true, name: "index_dataset_relationships_unique_keys"
      # One active join path per ordered dataset pair: a second active
      # relationship would make the join plan ambiguous (Q-02). Inactive
      # relationships are history, not join paths, so they may repeat.
      t.index [ :dataset_id, :related_dataset_id ], unique: true,
              where: "status = 'active'",
              name: "index_dataset_relationships_unique_active_path"
    end

    # FK target for the composite tenant constraints below (id is already
    # unique; the pair index just makes the composite reference legal).
    add_index :datasets, [ :id, :organization_id ], unique: true,
              name: "index_datasets_on_id_and_organization_id",
              algorithm: :concurrently

    add_foreign_key :dataset_relationships, :datasets,
                    column: [ :dataset_id, :organization_id ],
                    primary_key: [ :id, :organization_id ],
                    name: "fk_dataset_relationships_source_same_org",
                    validate: false
    add_foreign_key :dataset_relationships, :datasets,
                    column: [ :related_dataset_id, :organization_id ],
                    primary_key: [ :id, :organization_id ],
                    name: "fk_dataset_relationships_target_same_org",
                    validate: false
    # The table was created empty in this migration, so validation is
    # instant; strong_migrations requires the two-step pattern regardless.
    validate_foreign_key :dataset_relationships,
                         name: "fk_dataset_relationships_source_same_org"
    validate_foreign_key :dataset_relationships,
                         name: "fk_dataset_relationships_target_same_org"
  end
end
