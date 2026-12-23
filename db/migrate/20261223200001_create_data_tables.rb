# D-05 — Discovered tables of a data source (plan §7.2). Rows are
# created/refreshed by DiscoverDataSourceSchemaJob; D-06 builds the browsing
# and selection UI on top. Sync strategy columns arrive with I-01.
class CreateDataTables < ActiveRecord::Migration[8.0]
  def change
    create_table :data_tables do |t|
      t.references :organization, null: false, foreign_key: true
      t.references :data_source, null: false, foreign_key: true
      t.string :schema_name
      t.string :table_name, null: false
      t.string :display_name
      t.jsonb :columns_metadata, default: [], null: false
      t.boolean :selected_for_ingestion, default: false, null: false
      t.timestamps

      t.index [ :data_source_id, :table_name ], unique: true,
              name: "index_data_tables_on_data_source_and_table_name"
    end
  end
end
