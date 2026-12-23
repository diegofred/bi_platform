class CreateDataSources < ActiveRecord::Migration[8.1]
  def change
    create_table :data_sources do |t|
      t.references :organization, null: false, foreign_key: true
      t.string :name, null: false
      t.string :adapter_type, null: false
      t.jsonb :configuration, null: false, default: {}
      t.text :credentials_ciphertext
      t.string :status, null: false, default: "active"
      t.datetime :last_tested_at
      t.datetime :last_synced_at

      t.timestamps
    end

    add_check_constraint :data_sources,
                         "adapter_type IN ('postgresql', 'mysql', 'rest_api', 'csv', 'xlsx')",
                         name: "data_sources_adapter_type_check"
    add_check_constraint :data_sources,
                         "status IN ('active', 'disabled')",
                         name: "data_sources_status_check"
  end
end
