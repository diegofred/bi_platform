require "rails_helper"

RSpec.describe Metric, type: :model do
  # The schema validation reads the dataset's persisted version snapshot, so
  # every example builds its field against a saved dataset.
  let(:dataset) { create(:dataset, :with_items_schema) }

  describe "validations" do
    it "accepts a base metric over an existing numeric field" do
      expect(build(:metric, dataset: dataset)).to be_valid
    end

    it "requires a name, unique per dataset case-insensitively" do
      metric = create(:metric)

      expect(build(:metric, dataset: metric.dataset, name: metric.name.upcase)).not_to be_valid
    end

    it "requires field_name and aggregation for a base metric" do
      expect(build(:metric, dataset: dataset, field_name: nil)).not_to be_valid
      expect(build(:metric, dataset: dataset, aggregation: nil)).not_to be_valid
    end
  end

  describe "aggregation allowlist (S-02 AC 1, plan §10.3)" do
    it "accepts exactly the six controlled aggregations" do
      %w[SUM COUNT COUNT_DISTINCT AVG MIN MAX].each do |aggregation|
        expect(build(:metric, dataset: dataset, aggregation: aggregation)).to be_valid
      end
    end

    it "rejects other aggregations with the stable :unsupported_aggregation code" do
      metric = build(:metric, dataset: dataset, aggregation: "MEDIAN")

      expect(metric).not_to be_valid
      expect(metric.errors.details[:aggregation]).to include(error: :unsupported_aggregation)
      expect(metric.errors[:aggregation].join).to include("MEDIAN")
    end
  end

  describe "schema validation (S-02 AC 2, plan §18.4)" do
    it "rejects a field that does not exist in the dataset's schema snapshot" do
      metric = build(:metric, dataset: dataset, field_name: "no_such_field")

      expect(metric).not_to be_valid
      expect(metric.errors[:field_name])
        .to include('references the field "no_such_field", which does not exist in the dataset schema')
    end

    it "rejects SUM/AVG over a non-numeric field" do
      metric = build(:metric, dataset: dataset, field_name: "name", aggregation: "SUM")

      expect(metric).not_to be_valid
      expect(metric.errors[:field_name].join).to include("not compatible")
    end

    it "accepts COUNT over any field and MIN/MAX over orderable fields" do
      expect(build(:metric, dataset: dataset, field_name: "name", aggregation: "COUNT")).to be_valid
      expect(build(:metric, dataset: dataset, field_name: "name", aggregation: "COUNT_DISTINCT")).to be_valid
      expect(build(:metric, dataset: dataset, field_name: "name", aggregation: "MIN")).to be_valid
      expect(build(:metric, dataset: dataset, field_name: "updated_at", aggregation: "MAX")).to be_valid
    end

    it "rejects MIN over a boolean field" do
      expect(build(:metric, dataset: dataset, field_name: "active", aggregation: "MIN")).not_to be_valid
    end
  end

  describe "calculated metrics (S-02 AC 3, plan §10.3)" do
    it "accepts an expression referencing a sibling metric" do
      create(:metric, dataset: dataset, name: "Revenue", field_name: "amount", aggregation: "SUM")
      calculated = build(:metric, dataset: dataset, name: "Revenue x2",
                                  field_name: nil, aggregation: nil, expression: "Revenue * 2")

      expect(calculated).to be_valid
    end

    it "rejects an expression referencing an unknown metric" do
      calculated = build(:metric, dataset: dataset, name: "Broken",
                                  field_name: nil, aggregation: nil, expression: "Nope * 2")

      expect(calculated).not_to be_valid
      expect(calculated.errors[:expression].join).to include("Nope")
    end

    it "rejects a self-reference" do
      calculated = build(:metric, dataset: dataset, name: "Loop",
                                  field_name: nil, aggregation: nil, expression: "Loop + 1")

      expect(calculated).not_to be_valid
      expect(calculated.errors[:expression].join).to include("Loop")
    end

    it "rejects an expression combined with a base aggregation" do
      create(:metric, dataset: dataset, name: "Revenue", field_name: "amount", aggregation: "SUM")
      calculated = build(:metric, dataset: dataset, name: "Mixed",
                                  field_name: "amount", aggregation: "SUM", expression: "Revenue * 2")

      expect(calculated).not_to be_valid
      expect(calculated.errors[:aggregation]).to be_present
    end

    it "rejects arbitrary SQL strings (injection attempts)" do
      injections = [
        "Revenue); DROP TABLE metrics; --",
        "SELECT * FROM metrics",
        "Revenue' OR '1'='1",
        "SUM(amount); DELETE FROM metrics",
        "Revenue /* comment */ + 1",
        "COUNT(*)"
      ]
      injections.each do |injection|
        calculated = build(:metric, dataset: dataset, name: "Evil",
                                    field_name: nil, aggregation: nil, expression: injection)

        expect(calculated).not_to be_valid, "accepted #{injection.inspect}"
        expect(calculated.errors[:expression]).to be_present
      end
    end

    it "rejects an expression referencing an inactive sibling metric" do
      create(:metric, dataset: dataset, name: "Revenue", field_name: "amount", aggregation: "SUM", is_active: false)
      calculated = build(:metric, dataset: dataset, name: "Derived",
                                  field_name: nil, aggregation: nil, expression: "Revenue * 2")

      expect(calculated).not_to be_valid
    end
  end

  describe "deactivation (S-02 AC 4)" do
    it "excludes an inactive metric from the active scope without deleting it" do
      metric = create(:metric)

      expect { metric.update!(is_active: false) }
        .not_to change(described_class, :count)
      expect(described_class.active).not_to include(metric)
      expect(described_class.where(dataset: metric.dataset)).to include(metric)
    end
  end

  describe "tenant derivation (plan §6.3)" do
    it "always takes the organization from the dataset, never from the caller" do
      other_organization = create(:organization)

      metric = described_class.new(dataset: dataset, organization: other_organization)
      metric.valid?

      expect(metric.organization_id).to eq(dataset.organization_id)
    end
  end
end
