require "rails_helper"

RSpec.describe DataTable, type: :model do
  describe "validations" do
    it "requires a table name" do
      expect(build(:data_table, table_name: nil)).not_to be_valid
    end

    it "mirrors the organization of its data source (tenant invariant)" do
      source = create(:data_source)
      table = build(:data_table, data_source: source, organization: create(:organization))

      expect(table).to be_valid.and have_attributes(organization_id: source.organization_id)
    end
  end

  describe "#refresh_from!" do
    it "updates the columns metadata and keeps identity stable" do
      table = create(:data_table, columns_metadata: [ { "name" => "id" } ])

      table.refresh_from!(name: table.table_name, columns: [ { name: "id", type: "integer" }, { name: "note", type: "text" } ])

      expect(table.reload.columns_metadata).to eq(
        [ { "name" => "id", "type" => "integer" }, { "name" => "note", "type" => "text" } ]
      )
    end

    it "prunes sync configuration that references a dropped column (I-01)" do
      table = create(:data_table, columns_metadata: [ { "name" => "id" }, { "name" => "updated_at" } ])
      table.update!(sync_strategy: "incremental", sync_configuration: { "cursor_column" => "updated_at" },
                    primary_key_metadata: [ "id", "updated_at" ])
      table.refresh_from!(name: table.table_name, columns: [ { name: "id" } ])

      expect(table.reload).to have_attributes(sync_strategy: "full_refresh", primary_key_metadata: [ "id" ])
    end

    it "keeps a sync configuration whose columns still exist" do
      table = create(:data_table, columns_metadata: [ { "name" => "id" }, { "name" => "updated_at" } ])
      table.update!(sync_strategy: "incremental", sync_configuration: { "cursor_column" => "updated_at" },
                    primary_key_metadata: [ "id" ])
      table.refresh_from!(name: table.table_name, columns: table.column_names.map { |name| { name: name } })

      expect(table.reload).to have_attributes(sync_strategy: "incremental", cursor_column: "updated_at", primary_key_metadata: [ "id" ])
    end
  end

  describe "sync strategy configuration (I-01)" do
    # Runs the validations and returns the errors object for one-expectation
    # rejection examples.
    def errors_for(attributes)
      table = build(:data_table, attributes)
      table.validate
      table.errors
    end

    it "defaults to full refresh with an empty configuration" do
      expect(create(:data_table)).to have_attributes(
        sync_strategy: "full_refresh",
        sync_configuration: {},
        primary_key_metadata: []
      )
    end

    it "rejects an unknown strategy" do
      expect(errors_for(sync_strategy: "streaming")).to have_key(:sync_strategy)
    end

    it "accepts incremental with a cursor column present in the metadata (AC 1)" do
      table = build(:data_table, sync_strategy: "incremental",
                                 sync_configuration: { "cursor_column" => "id" })

      expect(table).to be_valid.and have_attributes(cursor_column: "id")
    end

    it "rejects incremental without a cursor column with a clear error (AC 1)" do
      expect(errors_for(sync_strategy: "incremental")[:sync_configuration].join).to include("cursor column")
    end

    it "rejects incremental with a cursor column that is not in the metadata (AC 1)" do
      expect(errors_for(sync_strategy: "incremental",
                        sync_configuration: { "cursor_column" => "dropped_column" })[:sync_configuration].join)
        .to include("dropped_column")
    end

    it "rejects full refresh that carries a cursor column (AC 2)" do
      expect(errors_for(sync_configuration: { "cursor_column" => "id" })[:sync_configuration].join)
        .to include("must not include a cursor column")
    end

    it "drops a blank cursor column instead of storing it" do
      table = create(:data_table, sync_configuration: { "cursor_column" => "" })

      expect(table.reload.sync_configuration).to eq({})
    end

    it "rejects primary key columns that are not in the metadata" do
      expect(errors_for(primary_key_metadata: [ "nope" ])[:primary_key_metadata].join).to include("nope")
    end

    it "accepts valid primary key columns" do
      expect(build(:data_table, primary_key_metadata: [ "id" ])).to be_valid
    end
  end
end
