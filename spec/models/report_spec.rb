require "rails_helper"

RSpec.describe Report do
  subject(:report) { build(:report, dataset: dataset, organization: dataset.organization) }

  let(:dataset) { create(:dataset, :with_items_schema) }

  it "is valid with a name, its dataset and a minimal definition" do
    expect(report).to be_valid
  end

  describe "#name" do
    it "is required" do
      report.name = ""

      expect(report).not_to be_valid
      expect(report.errors[:name]).to be_present
    end
  end

  describe "#visualization_type" do
    it "accepts only the MVP allowlist" do
      Report::VISUALIZATION_TYPES.each do |type|
        expect(build(:report, dataset: dataset, organization: dataset.organization,
                              visualization_type: type)).to be_valid
      end

      report.visualization_type = "scatter3d"

      expect(report).not_to be_valid
    end
  end

  describe "#status" do
    it "accepts only the defined statuses" do
      Report::STATUSES.each do |status|
        expect(build(:report, dataset: dataset, organization: dataset.organization,
                              status: status)).to be_valid
      end

      report.status = "deleted"

      expect(report).not_to be_valid
    end
  end

  describe "#query_definition (R-01 AC 2: validated against Q-01 on save)" do
    it "accepts a definition whose fields exist on the dataset" do
      create(:dimension, dataset: dataset, name: "name", field_name: "name", data_type: "string")
      create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")

      report.query_definition = {
        "dataset" => dataset.slug, "dimensions" => [ "name" ], "metrics" => [ "total_revenue" ]
      }

      expect(report).to be_valid
    end

    it "rejects an unknown field with the validator's message" do
      report.query_definition = { "dataset" => dataset.slug, "metrics" => [ "nope" ] }

      expect(report).not_to be_valid
      expect(report.errors[:query_definition].join).to include("nope")
    end

    it "rejects a non-allowlisted operator" do
      report.query_definition = {
        "dataset" => dataset.slug,
        "filters" => [ { "field" => "name", "operator" => "MATCHES", "value" => "x" } ]
      }

      expect(report).not_to be_valid
      expect(report.errors[:query_definition].join).to include("not an allowed operator")
    end

    it "rejects a definition naming another dataset than the report's own" do
      report.query_definition = { "dataset" => "no_such_dataset" }

      expect(report).not_to be_valid
      # An unknown slug is necessarily a mismatch with the report's own
      # dataset; the stable targeting error is what the model reports.
      expect(report.errors[:query_definition].join).to include(%("#{dataset.slug}"))
    end

    it "rejects a definition targeting another dataset than the report's own" do
      other = create(:dataset, :with_items_schema, organization: dataset.organization)

      report.query_definition = { "dataset" => other.slug }

      expect(report).not_to be_valid
      expect(report.errors[:query_definition].join).to include(%("#{dataset.slug}"))
    end

    it "rejects a non-object definition" do
      report.query_definition = "dataset"

      expect(report).not_to be_valid
      expect(report.errors[:query_definition]).to include("must be an object")
    end
  end

  describe "#dataset_version pinning (§12.3)" do
    it "pins the dataset's current version on create" do
      report.save!

      expect(report.dataset_version).to eq(dataset.current_version)
    end

    it "re-pins when the definition changes and keeps the pin otherwise" do
      report.save!
      original = report.dataset_version

      dataset.update!(name: "Renamed dataset")
      report.update!(description: "just text")
      expect(report.reload.dataset_version).to eq(original)

      report.update!(query_definition: { "dataset" => dataset.slug })
      expect(report.reload.dataset_version).to eq(dataset.reload.current_version)
    end
  end

  describe "cross-tenant dataset reference (R-01 AC 4)" do
    it "rejects a dataset of another organization at the model level" do
      foreign_dataset = create(:dataset, :with_items_schema)

      report = build(:report, organization: create(:organization), dataset: foreign_dataset)

      expect(report).not_to be_valid
      expect(report.errors[:dataset]).to include("belongs to another organization")
    end

    it "rejects it at the database level even when validations are skipped" do
      foreign_dataset = create(:dataset, :with_items_schema)

      report = build(:report, organization: create(:organization), dataset: foreign_dataset)

      expect { report.save!(validate: false) }
        .to raise_error(ActiveRecord::InvalidForeignKey)
    end
  end

  describe "destroying a report" do
    it "keeps the execution audit trail and nullifies the report reference" do
      report.save!
      execution = create(:query_execution, dataset: dataset, user: create(:user),
                                           report: report)

      expect { report.destroy! }.not_to change(QueryExecution, :count)
      expect(execution.reload.report_id).to be_nil
    end
  end
end
