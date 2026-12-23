require "rails_helper"

RSpec.describe NormalizeIngestionBatchJob, type: :job do
  let(:source) do
    create(:data_source, adapter_type: "postgresql",
                         configuration: ConnectorTestDatabase.reader_configuration,
                         credentials: ConnectorTestDatabase.reader_credentials)
  end
  let(:sync_job) { create(:sync_job, data_source: source).start! }
  let(:data_table) do
    create(:data_table, data_source: source, table_name: "connector_items",
                        columns_metadata: item_columns, selected_for_ingestion: true)
  end
  let(:batch) do
    create(:ingestion_batch, data_source: source, data_table: data_table, sync_job: sync_job)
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

  def analytics_row_count
    target = Ingestion::SchemaManager.analytics_table_name(data_table)
    return 0 unless Ingestion::SchemaManager.table_exists?(target)

    ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM #{Ingestion::SchemaManager.quoted_table_name(target)}"
    ).to_i
  end

  def stage_the_batch
    Ingestion::Orchestrator.extract_and_stage!(batch)
  end

  it "publishes the staged batch into analytics and finalizes the sync" do
    stage_the_batch

    described_class.perform_now(batch.id)

    expect(batch.reload.status).to eq("succeeded")
    expect(analytics_row_count).to eq(ConnectorTestDatabase::ITEM_COUNT)
    expect(source.reload.last_synced_at).to be_present
    expect(sync_job.reload.status).to eq("succeeded")
  end

  it "no-ops for an unknown batch id" do
    expect { described_class.perform_now(batch.id + 10_000) }.not_to raise_error
  end

  it "no-ops for a terminal batch (idempotent on retry)" do
    stage_the_batch
    described_class.perform_now(batch.id)
    published_at = source.reload.last_synced_at

    described_class.perform_now(batch.id)

    expect(batch.reload.status).to eq("succeeded")
    expect(source.reload.last_synced_at).to eq(published_at)
  end

  it "dead-letters the batch when publication is refused and keeps the previous analytics (I-09)" do
    stage_the_batch
    batch.update!(records_read: batch.records_read + 1)

    # Publication refusal is deterministic, so every retry is refused too;
    # the batch reaches the terminal failed state after the last attempt.
    perform_enqueued_jobs { described_class.perform_now(batch.id) }

    expect(batch.reload.status).to eq("failed")
    expect(batch.error_details["stage"]).to eq("publish")
    expect(batch.error_details["error"]).to include("do not account for every read row")
    expect(analytics_row_count).to eq(0)
    expect(sync_job.reload.status).to eq("failed")
    expect(sync_job.error_summary).to include("do not account for every read row")
  end
end
