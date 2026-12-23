require "rails_helper"

RSpec.describe IngestDataTableJob, type: :job do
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

  def run_ingest(batch_id = batch.id)
    described_class.perform_now(batch_id)
  end

  it "stages the batch and enqueues the normalize stage" do
    expect { run_ingest }.to have_enqueued_job(NormalizeIngestionBatchJob).with(batch.id)

    expect(batch.reload.status).to eq("running")
    expect(batch.records_read).to eq(ConnectorTestDatabase::ITEM_COUNT)
  end

  it "no-ops for an unknown batch id" do
    expect { run_ingest(batch.id + 10_000) }.not_to raise_error
    expect(IngestionBatch.count).to eq(1)
  end

  it "no-ops for a terminal batch (idempotent on retry)" do
    run_ingest
    NormalizeIngestionBatchJob.perform_now(batch.id)
    expect(batch.reload.status).to eq("succeeded")

    expect { run_ingest }.not_to have_enqueued_job(NormalizeIngestionBatchJob)
    expect(batch.reload.status).to eq("succeeded")
  end

  it "no-ops when the organization cannot be re-resolved server-side (T-02 rule)" do
    allow(TenantContext).to receive(:resolve_organization!).and_raise(ActiveRecord::RecordNotFound)

    expect { run_ingest }.not_to have_enqueued_job(NormalizeIngestionBatchJob)
    expect(batch.reload.status).to eq("pending")
  end

  describe "mid-pipeline failure and retry (I-04 AC 3, I-09)" do
    let(:failing_connector) do
      Class.new(Connectors::Postgresql) do
        def extract(table:, **)
          yielded = false
          super(table: table, batch_size: 10) do |rows|
            raise "injected mid-pipeline failure" if yielded

            yielded = true
            yield rows
          end
        end
      end
    end

    # I-09 — the retry chain is drained by the test adapter, so the policy's
    # real chain (backoff, max attempts, dead-letter) runs in-spec.
    def run_with_retries(batch_id)
      perform_enqueued_jobs { run_ingest(batch_id) }
    end

    it "dead-letters the batch after the retries, keeps previous analytics intact" do
      run_ingest
      NormalizeIngestionBatchJob.perform_now(batch.id)
      expect(analytics_row_count).to eq(ConnectorTestDatabase::ITEM_COUNT)

      allow(Connectors::Registry).to receive(:resolve)
        .with("postgresql").and_return(failing_connector)

      failed_sync = create(:sync_job, data_source: source).start!
      failed_batch = create(:ingestion_batch, data_source: source, data_table: data_table,
                                              sync_job: failed_sync)
      run_with_retries(failed_batch.id)

      expect(failed_batch.reload.status).to eq("failed")
      expect(failed_batch.error_details["error"]).to include("injected mid-pipeline failure")
      expect(failed_sync.reload.status).to eq("failed")
      expect(analytics_row_count).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(Ingestion::SchemaManager.table_exists?(Ingestion::SchemaManager.staging_table_name(failed_batch)))
        .to be(false)
    end

    it "completes the load when the retry recovers (I-09)" do
      run_ingest
      NormalizeIngestionBatchJob.perform_now(batch.id)
      expect(analytics_row_count).to eq(ConnectorTestDatabase::ITEM_COUNT)

      allow(Connectors::Registry).to receive(:resolve)
        .with("postgresql").and_return(failing_connector, Connectors::Postgresql)

      retry_sync = create(:sync_job, data_source: source).start!
      retry_batch = create(:ingestion_batch, data_source: source, data_table: data_table,
                                             sync_job: retry_sync)
      run_with_retries(retry_batch.id)

      expect(retry_batch.reload.status).to eq("succeeded")
      expect(analytics_row_count).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(retry_sync.reload.status).to eq("succeeded")
    end
  end
end
