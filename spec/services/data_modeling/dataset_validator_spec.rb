require "rails_helper"

RSpec.describe DataModeling::DatasetValidator do
  let(:organization) { create(:organization) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  def validator = described_class.new(dataset)

  # Stands in for data written without validation (bypassing the model's
  # rules also skips its before_validation organization derivation, so the
  # tenant column is set explicitly).
  def persist_invalid!(attributes)
    record = build(attributes.delete(:kind), **attributes)
    record.organization_id ||= dataset.organization_id
    record.save!(validate: false)
    record
  end

  describe "#call" do
    it "reports a valid dataset as valid with empty error lists" do
      create(:dimension, dataset: dataset, name: "Product", field_name: "name", data_type: "string")
      create(:metric, dataset: dataset, name: "Total", field_name: "amount", aggregation: "SUM")

      result = validator.call

      expect(result[:valid]).to be(true)
      expect(result[:dimensions].sole[:errors]).to be_empty
      expect(result[:metrics].sole[:errors]).to be_empty
      expect(result[:relationships]).to be_empty
    end

    it "reports a dimension whose field no longer exists in the current schema" do
      create(:dimension, dataset: dataset, name: "Product", field_name: "name", data_type: "string")
      # The schema moves on (a new version over a different source table);
      # the dimension is now stale and the validator reports it.
      other_table = create(:data_table, data_source: create(:data_source, organization: organization),
                                        table_name: "connector_other",
                                        columns_metadata: [ { "name" => "other_id", "type" => "integer",
                                                              "nullable" => false } ])
      dataset.update!(definition: { "source_tables" => [ other_table.id ] })

      result = validator.call

      expect(result[:valid]).to be(false)
      expect(result[:dimensions].sole[:errors].join).to include('references the field "name"')
    end

    it "reports a metric whose aggregation does not fit the field type" do
      persist_invalid!(kind: :metric, dataset: dataset, name: "Bad", field_name: "name", aggregation: "SUM")

      result = validator.call

      expect(result[:valid]).to be(false)
      expect(result[:metrics].sole[:errors].join).to include("not compatible")
    end

    it "reports a calculated metric with an invalid expression" do
      persist_invalid!(kind: :metric, dataset: dataset, name: "Bad",
                       expression: "Revenue); DROP TABLE metrics; --")

      result = validator.call

      expect(result[:valid]).to be(false)
      expect(result[:metrics].sole[:errors]).not_to be_empty
    end

    it "reports an inactive metric too (it stays part of the model)" do
      persist_invalid!(kind: :metric, dataset: dataset, name: "Bad", field_name: "name",
                       aggregation: "SUM", is_active: false)

      expect(validator.call[:valid]).to be(false)
    end

    it "reports a relationship whose keys do not resolve on both endpoints" do
      persist_invalid!(kind: :dataset_relationship, dataset: dataset,
                       related_dataset: create(:dataset, :with_items_schema, organization: organization),
                       source_key: "id", target_key: "missing_key")

      result = validator.call

      expect(result[:valid]).to be(false)
      errors = result[:relationships].sole[:errors].join
      expect(errors).to include("missing_key")
    end

    it "reports a relationship whose keys are not type-compatible" do
      # name (text) vs id (integer): both exist, but an equality join between
      # the type families is refused. The row stands in for data written
      # without validation; the validator reports it.
      persist_invalid!(kind: :dataset_relationship, dataset: dataset,
                       related_dataset: create(:dataset, :with_items_schema, organization: organization),
                       source_key: "name", target_key: "id")

      result = validator.call

      expect(result[:valid]).to be(false)
      expect(result[:relationships].sole[:errors].join).to include("not type-compatible")
    end

    it "reports a valid relationship without errors" do
      create(:dataset_relationship, dataset: dataset, source_key: "id", target_key: "id")

      result = validator.call

      expect(result[:relationships].sole[:errors]).to be_empty
      expect(result[:valid]).to be(true)
    end
  end
end
