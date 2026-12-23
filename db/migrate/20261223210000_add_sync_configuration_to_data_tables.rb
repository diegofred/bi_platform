# I-01 — Per-table sync strategy configuration (plan §7.2 data_tables).
# The strategy and its configuration are the contract the ingestion pipeline
# (I-02/I-04/I-05) consumes; no execution lands in this migration.
class AddSyncConfigurationToDataTables < ActiveRecord::Migration[8.0]
  def change
    add_column :data_tables, :primary_key_metadata, :jsonb, default: [], null: false
    add_column :data_tables, :sync_strategy, :string, default: "full_refresh", null: false
    add_column :data_tables, :sync_configuration, :jsonb, default: {}, null: false
  end
end
