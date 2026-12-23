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
  end
end
