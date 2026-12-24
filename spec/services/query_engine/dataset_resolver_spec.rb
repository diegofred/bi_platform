require "rails_helper"

RSpec.describe QueryEngine::DatasetResolver do
  let(:organization) { create(:organization) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization, name: "Sales") }
  let(:definition) { QueryEngine::Definition.new("dataset" => dataset.slug) }

  def resolve(definition = self.definition, organization: self.organization, **options)
    described_class.resolve(definition, organization: organization, **options)
  end

  def code_for(definition = self.definition, **options)
    resolve(definition, **options)
  rescue QueryEngine::ResolutionError => e
    e.code
  end

  it "resolves the dataset, its current version and the materialized target (AC 1)" do
    resolution = resolve

    expect(resolution.dataset).to eq(dataset)
    expect(resolution.version).to eq(dataset.dataset_versions.find_by(version: dataset.current_version))
    expect(resolution.target.kind).to eq(:materialized)
    expect(resolution.target.table).to eq("analytics.ds#{dataset.id}")
  end

  it "resolves a dataset only inside the caller's organization (T-02 rule)" do
    create(:dataset, :with_items_schema, organization: create(:organization), name: "Foreign dataset")

    expect(code_for(QueryEngine::Definition.new("dataset" => "foreign-dataset"))).to eq(:unknown_dataset)
  end

  it "rejects an unknown dataset slug" do
    expect(code_for(QueryEngine::Definition.new("dataset" => "nope"))).to eq(:unknown_dataset)
  end

  it "rejects a dataset whose current version is missing (metadata changed underneath)" do
    DatasetVersion.where(dataset_id: dataset.id).delete_all

    expect(code_for).to eq(:dataset_has_no_version)
  end

  describe "view datasets (live query target)" do
    let(:dataset) do
      create(:dataset, organization: organization, name: "Live sales",
                       materialization_strategy: "view", definition: { "source_tables" => [ table.id ] })
    end
    let(:table) do
      create(:data_table, data_source: create(:data_source, organization: organization),
                          table_name: "connector_items")
    end

    it "resolves the snapshot's source tables to the organization's own DataTables" do
      resolution = resolve

      expect(resolution.target.kind).to eq(:view)
      expect(resolution.target.tables.size).to eq(1)
      expect(resolution.target.tables.first.table).to eq(table)
      expect(resolution.target.tables.first.name).to eq("connector_items")
      expect(resolution.target.tables.first.columns).to be_present
    end

    it "fails safely when a snapshot table points outside the organization" do
      version = dataset.dataset_versions.find_by(version: dataset.current_version)
      DatasetVersion.where(id: version.id)
                    .update_all(schema_snapshot: { "tables" => [ { "id" => 999_999_999, "name" => "connector_items",
                                                                   "columns" => [ { "name" => "id", "type" => "integer" } ] } ] })

      expect(code_for).to eq(:source_table_missing)
    end

    it "fails safely when a name-only snapshot entry is ambiguous" do
      create(:data_table, data_source: create(:data_source, organization: organization),
                          table_name: "connector_items")
      version = dataset.dataset_versions.find_by(version: dataset.current_version)
      DatasetVersion.where(id: version.id)
                    .update_all(schema_snapshot: { "tables" => [ { "name" => "connector_items",
                                                                   "columns" => [ { "name" => "id", "type" => "integer" } ] } ] })

      expect(code_for).to eq(:ambiguous_source_table)
    end

    it "fails safely when a snapshot table has no column metadata" do
      version = dataset.dataset_versions.find_by(version: dataset.current_version)
      DatasetVersion.where(id: version.id)
                    .update_all(schema_snapshot: { "tables" => [ { "id" => table.id, "name" => "connector_items",
                                                                   "columns" => [] } ] })

      expect(code_for).to eq(:source_table_has_no_columns)
    end

    it "fails safely when the snapshot records no source tables" do
      version = dataset.dataset_versions.find_by(version: dataset.current_version)
      DatasetVersion.where(id: version.id).update_all(schema_snapshot: { "tables" => [] })

      expect(code_for).to eq(:dataset_has_no_source_tables)
    end
  end

  describe "permission hook (AC 3)" do
    it "passes the dataset through the authorizer and rejects a denial" do
      authorizer = QueryEngine::FieldAuthorizer.new
      allow(authorizer).to receive(:dataset_authorized?).and_return(false)

      expect(code_for(authorizer: authorizer)).to eq(:dataset_not_authorized)
    end

    it "invokes the authorizer with the resolved dataset" do
      authorizer = instance_double(QueryEngine::FieldAuthorizer, dataset_authorized?: true)
      resolve(authorizer: authorizer)

      expect(authorizer).to have_received(:dataset_authorized?).with(dataset)
    end
  end
end
