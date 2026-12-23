require "rails_helper"

RSpec.describe DataModeling::SchemaValidator do
  subject(:validator) { described_class.new(schema_snapshot) }

  let(:schema_snapshot) do
    { "tables" => [
      { "name" => "connector_items", "columns" => [
        { "name" => "id", "type" => "integer" },
        { "name" => "name", "type" => "text" },
        { "name" => "amount", "type" => "integer" },
        { "name" => "active", "type" => "boolean" },
        { "name" => "updated_at", "type" => "timestamp without time zone" }
      ] }
    ] }
  end

  describe "field existence (plan §18.4)" do
    it "accepts a field present in the snapshot" do
      expect(validator.field_errors("amount")).to be_empty
    end

    it "rejects an unknown field" do
      expect(validator.field_errors("nope").join).to include("nope")
    end
  end

  describe "dimension type compatibility" do
    it "accepts compatible declarations" do
      expect(validator.dimension_errors(field_name: "name", data_type: "string")).to be_empty
      expect(validator.dimension_errors(field_name: "amount", data_type: "number")).to be_empty
      expect(validator.dimension_errors(field_name: "active", data_type: "boolean")).to be_empty
      expect(validator.dimension_errors(field_name: "updated_at", data_type: "datetime")).to be_empty
    end

    it "rejects incompatible declarations" do
      expect(validator.dimension_errors(field_name: "name", data_type: "number")).to be_present
      expect(validator.dimension_errors(field_name: "active", data_type: "string")).to be_present
      expect(validator.dimension_errors(field_name: "amount", data_type: "date")).to be_present
    end
  end

  describe "aggregation compatibility (plan §10.3)" do
    it "accepts SUM/AVG only over numeric fields" do
      expect(validator.metric_errors(field_name: "amount", aggregation: "SUM")).to be_empty
      expect(validator.metric_errors(field_name: "amount", aggregation: "AVG")).to be_empty
      expect(validator.metric_errors(field_name: "name", aggregation: "SUM")).to be_present
      expect(validator.metric_errors(field_name: "updated_at", aggregation: "AVG")).to be_present
    end

    it "accepts COUNT/COUNT_DISTINCT over any field" do
      expect(validator.metric_errors(field_name: "name", aggregation: "COUNT")).to be_empty
      expect(validator.metric_errors(field_name: "active", aggregation: "COUNT_DISTINCT")).to be_empty
    end

    it "accepts MIN/MAX over orderable fields and rejects booleans" do
      expect(validator.metric_errors(field_name: "name", aggregation: "MIN")).to be_empty
      expect(validator.metric_errors(field_name: "updated_at", aggregation: "MAX")).to be_empty
      expect(validator.metric_errors(field_name: "active", aggregation: "MIN")).to be_present
    end
  end
end
