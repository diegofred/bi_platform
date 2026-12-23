require "rails_helper"

RSpec.describe Dimension, type: :model do
  # The schema validation reads the dataset's persisted version snapshot, so
  # every example builds its field against a saved dataset.
  let(:dataset) { create(:dataset, :with_items_schema) }

  describe "validations" do
    it "accepts a dimension over an existing schema field" do
      expect(build(:dimension, dataset: dataset)).to be_valid
    end

    it "requires a name and a field name" do
      expect(build(:dimension, dataset: dataset, name: nil)).not_to be_valid
      expect(build(:dimension, dataset: dataset, field_name: nil)).not_to be_valid
    end

    it "uniquifies the name within the dataset, case-insensitively" do
      dimension = create(:dimension)

      expect(build(:dimension, dataset: dimension.dataset, name: dimension.name.upcase)).not_to be_valid
    end

    it "rejects a data_type outside the semantic allowlist" do
      expect(build(:dimension, dataset: dataset, data_type: "jsonb_everything")).not_to be_valid
    end

    it "rejects a negative position" do
      expect(build(:dimension, dataset: dataset, position: -1)).not_to be_valid
    end
  end

  describe "schema validation (S-02 AC 2)" do
    it "rejects a field that does not exist in the dataset's schema snapshot" do
      dimension = build(:dimension, dataset: dataset, field_name: "no_such_field")

      expect(dimension).not_to be_valid
      expect(dimension.errors[:field_name])
        .to include('references the field "no_such_field", which does not exist in the dataset schema')
    end

    it "rejects an incompatible declared type (plan §18.4)" do
      dimension = build(:dimension, dataset: dataset, field_name: "name", data_type: "number")

      expect(dimension).not_to be_valid
      expect(dimension.errors[:field_name].join).to include("not compatible")
    end

    it "accepts compatible types across the semantic matrix" do
      expect(build(:dimension, dataset: dataset, field_name: "amount", data_type: "number")).to be_valid
      expect(build(:dimension, dataset: dataset, field_name: "active", data_type: "boolean")).to be_valid
      expect(build(:dimension, dataset: dataset, field_name: "updated_at", data_type: "datetime")).to be_valid
      expect(build(:dimension, dataset: dataset, field_name: "updated_at", data_type: "date")).to be_valid
    end
  end

  describe "tenant derivation (plan §6.3)" do
    it "always takes the organization from the dataset, never from the caller" do
      other_organization = create(:organization)

      dimension = described_class.new(dataset: dataset, organization: other_organization)
      dimension.valid?

      expect(dimension.organization_id).to eq(dataset.organization_id)
    end
  end
end
