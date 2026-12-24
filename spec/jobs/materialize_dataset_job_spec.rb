require "rails_helper"

RSpec.describe MaterializeDatasetJob, type: :job do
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
  let(:dataset) do
    create(:dataset, organization: organization, definition: { "source_tables" => [ data_table.id ] })
  end

  before { ConnectorTestDatabase.reset }

  def item_columns
    [
      { "name" => "id", "type" => "integer", "nullable" => false },
      { "name" => "name", "type" => "text", "nullable" => false },
      { "name" => "amount", "type" => "integer", "nullable" => false },
      { "name" => "updated_at", "type" => "timestamp without time zone", "nullable" => false }
    ]
  end

  def ingest_table!
    sync_job = create(:sync_job, data_source: source).start!
    batch = create(:ingestion_batch, data_source: source, data_table: data_table, sync_job: sync_job)
    IngestDataTableJob.perform_now(batch.id)
    NormalizeIngestionBatchJob.perform_now(batch.id)
  end

  def published_table
    Ingestion::SchemaManager.validate_qualified_name!("analytics.ds#{dataset.id}")
  end

  it "materializes the dataset and marks it active (AC 1 via the job path)" do
    ingest_table!

    described_class.perform_now(organization.id, dataset.id)

    expect(dataset.reload.status).to eq("active")
    event = dataset.dataset_materializations.last
    expect(event).to be_succeeded
    expect(event.records_written).to eq(ConnectorTestDatabase::ITEM_COUNT)
    expect(
      ActiveRecord::Base.connection.select_value(
        "SELECT count(*) FROM #{Ingestion::SchemaManager.quoted_table_name(published_table)}"
      )
    ).to eq(ConnectorTestDatabase::ITEM_COUNT)
  end

  it "no-ops for an unknown organization (T-02 rule)" do
    expect { described_class.perform_now(dataset.id + 10_000, dataset.id) }.not_to raise_error
    expect(dataset.reload.status).to eq("draft")
    expect(dataset.dataset_materializations).to be_empty
  end

  it "no-ops for a dataset of another organization" do
    expect { described_class.perform_now(create(:organization).id, dataset.id) }.not_to raise_error
    expect(dataset.reload.status).to eq("draft")
    expect(dataset.dataset_materializations).to be_empty
  end

  it "no-ops for an unknown dataset id" do
    expect { described_class.perform_now(organization.id, dataset.id + 10_000) }.not_to raise_error
  end

  it "no-ops for a view dataset" do
    dataset.update!(materialization_strategy: "view")

    expect { described_class.perform_now(organization.id, dataset.id) }.not_to raise_error
    expect(dataset.dataset_materializations).to be_empty
  end

  it "logs a failed materialization without raising" do
    failing = instance_double(DataModeling::DatasetBuilder)
    allow(DataModeling::DatasetBuilder).to receive(:new).and_return(failing)
    allow(failing).to receive(:materialize!)
      .and_raise(DataModeling::DatasetBuilder::BuildError, "injected build failure")

    expect { described_class.perform_now(organization.id, dataset.id) }.not_to raise_error
    expect(dataset.reload.status).to eq("draft")
  end

  describe "scheduled refresh (recorded default)" do
    it "schedules the first refresh when refresh_interval is set" do
      ingest_table!
      dataset.update!(refresh_interval: 60)

      expect { described_class.perform_now(organization.id, dataset.id) }
        .to have_enqueued_job(RefreshDatasetJob).with(organization.id, dataset.id)
      expect(dataset.reload.next_refresh_at).to be_within(5.seconds).of(60.minutes.from_now)
    end

    it "does not start a second chain while a refresh is already pending" do
      ingest_table!
      dataset.update!(refresh_interval: 60, next_refresh_at: 30.minutes.from_now)

      expect { described_class.perform_now(organization.id, dataset.id) }
        .not_to have_enqueued_job(RefreshDatasetJob)
      expect(dataset.reload.next_refresh_at).to be_within(5.seconds).of(30.minutes.from_now)
    end
  end
end
