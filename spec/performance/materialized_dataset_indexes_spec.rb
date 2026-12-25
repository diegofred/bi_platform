require "rails_helper"

# H-05 — the indexes a materialized dataset table carries: one index per
# filterable/groupable dimension (the columns the semantic layer filters and
# groups by), deterministic per-position names, idempotent across
# re-materializations.
RSpec.describe DataModeling::DatasetBuilder do
  let(:organization) { create(:organization) }
  let(:source) do
    create(:data_source, organization: organization, adapter_type: "postgresql",
                         configuration: ConnectorTestDatabase.reader_configuration,
                         credentials: ConnectorTestDatabase.reader_credentials)
  end
  let(:data_table) do
    create(:data_table, organization: organization, data_source: source, table_name: "connector_items",
                        columns_metadata: item_columns, selected_for_ingestion: true)
  end
  let(:item_columns) do
    [
      { "name" => "id", "type" => "integer", "nullable" => false },
      { "name" => "name", "type" => "text", "nullable" => false },
      { "name" => "amount", "type" => "integer", "nullable" => false }
    ]
  end
  let(:dataset) do
    create(:dataset, organization: organization, definition: { "source_tables" => [ data_table.id ] })
  end
  let(:target) { "analytics.ds#{dataset.id}" }
  let(:builder) { described_class.new(dataset) }

  before { ConnectorTestDatabase.reset }

  def ingest_table!
    sync_job = create(:sync_job, data_source: source).start!
    batch = create(:ingestion_batch, data_source: source, data_table: data_table, sync_job: sync_job)
    IngestDataTableJob.perform_now(batch.id)
    NormalizeIngestionBatchJob.perform_now(batch.id)
  end

  def index_names_for(qualified_name)
    schema, table = qualified_name.split(".")
    ActiveRecord::Base.connection.select_values(
      "SELECT indexname FROM pg_indexes WHERE schemaname = '#{schema}' AND tablename = '#{table}'"
    )
  end

  def index_definition_for(qualified_name, name)
    schema, table = qualified_name.split(".")
    ActiveRecord::Base.connection.select_value(
      "SELECT indexdef FROM pg_indexes WHERE schemaname = '#{schema}' AND tablename = '#{table}' " \
      "AND indexname = '#{name}'"
    )
  end

  it "indexes the filterable/groupable dimension columns, not the others" do
    ingest_table!
    create(:dimension, dataset: dataset, field_name: "name", position: 0)
    create(:dimension, dataset: dataset, field_name: "amount", data_type: "number", position: 1)
    create(:dimension, dataset: dataset, field_name: "id", data_type: "number",
                       filterable: false, groupable: false, position: 2)

    builder.materialize!

    names = index_names_for(target)
    expect(names).to include("idx_ds#{dataset.id}_d0", "idx_ds#{dataset.id}_d1")
    expect(names).not_to include("idx_ds#{dataset.id}_d2")
    expect(index_definition_for(target, "idx_ds#{dataset.id}_d0")).to include("(name)")
  end

  it "re-materializing does not duplicate the dimension indexes" do
    ingest_table!
    create(:dimension, dataset: dataset, field_name: "name", position: 0)
    builder.materialize!
    builder.materialize!

    expect(index_names_for(target).count("idx_ds#{dataset.id}_d0")).to eq(1)
  end
end
