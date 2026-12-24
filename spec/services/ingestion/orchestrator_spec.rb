require "rails_helper"

RSpec.describe Ingestion::Orchestrator do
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
  let(:other_table) do
    create(:data_table, data_source: source, table_name: "connector_lookup",
                        columns_metadata: lookup_columns, selected_for_ingestion: true)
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

  def lookup_columns
    [
      { "name" => "code", "type" => "text", "nullable" => false },
      { "name" => "label", "type" => "text", "nullable" => false }
    ]
  end

  def analytics_row_count
    target = Ingestion::SchemaManager.analytics_table_name(data_table)
    return 0 unless Ingestion::SchemaManager.table_exists?(target)

    ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM #{Ingestion::SchemaManager.quoted_table_name(target)}"
    ).to_i
  end

  describe "#extract_and_stage!" do
    it "starts a pending batch, stages the source and persists the counters" do
      described_class.extract_and_stage!(batch)

      expect(batch.reload.status).to eq("running")
      expect(batch.records_read).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(batch.records_written).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(batch.started_at).to be_present
    end

    it "propagates a stage error and keeps the batch active for the retry policy (I-09)" do
      failing = Class.new(Connectors::Postgresql) do
        def extract(table:, **)
          yielded = false
          super(table: table, batch_size: 10) do |rows|
            raise "injected mid-extraction failure" if yielded

            yielded = true
            yield rows
          end
        end
      end
      allow(Connectors::Registry).to receive(:resolve).with("postgresql").and_return(failing)

      expect { described_class.extract_and_stage!(batch) }.to raise_error(/injected/)

      # I-09 — the batch stays running across attempts (the I-02 lock stays
      # held); the job's IngestionReliable policy owns the terminal failure.
      expect(batch.reload.status).to eq("running")
      expect(sync_job.reload.status).to eq("running")
    end
  end

  describe "#fail_batch!" do
    it "marks the batch failed, discards staging and folds the failure into the sync" do
      described_class.extract_and_stage!(batch)

      described_class.fail_batch!(batch, StandardError.new("injected mid-extraction failure"),
                                  stage: "extract")

      expect(batch.reload.status).to eq("failed")
      expect(batch.error_details["stage"]).to eq("extract")
      expect(batch.error_details["error"]).to include("injected")
      expect(Ingestion::SchemaManager.table_exists?(Ingestion::SchemaManager.staging_table_name(batch)))
        .to be(false)
      expect(sync_job.reload.status).to eq("failed")
      expect(sync_job.error_summary).to include("injected")
    end
  end

  describe "#cancel_batch!" do
    it "cancels an active batch, discards staging and folds the outcome into the sync (I-09 AC 2)" do
      described_class.extract_and_stage!(batch)

      described_class.cancel_batch!(batch, stage: "extract")

      expect(batch.reload.status).to eq("cancelled")
      expect(batch.error_details["stage"]).to eq("extract")
      expect(batch.error_details["error"]).to eq("ingestion cancelled")
      expect(Ingestion::SchemaManager.table_exists?(Ingestion::SchemaManager.staging_table_name(batch)))
        .to be(false)
      expect(sync_job.reload.status).to eq("failed")
    end

    it "keeps a batch that already reached another terminal state" do
      described_class.extract_and_stage!(batch)
      described_class.publish!(batch)

      described_class.cancel_batch!(batch, stage: "extract")

      expect(batch.reload.status).to eq("succeeded")
      expect(batch.error_details).to eq({})
    end
  end

  describe "#publish!" do
    it "publishes a staged batch, records the state and finalizes the sync (I-04 AC 4)" do
      described_class.extract_and_stage!(batch)
      source.update!(last_synced_at: nil)

      described_class.publish!(batch)

      expect(batch.reload.status).to eq("succeeded")
      expect(batch.completed_at).to be_present
      expect(analytics_row_count).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(source.reload.last_synced_at).to be_present
      expect(sync_job.reload.status).to eq("succeeded")
      expect(sync_job.records_read).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(Ingestion::SchemaManager.table_exists?(Ingestion::SchemaManager.staging_table_name(batch)))
        .to be(false)
    end

    it "refuses an unaccounted batch and keeps the previous analytics (I-09: the retry policy owns the failure)" do
      # The second batch must exist (pending) before the first publishes, so
      # the sync cannot finalize early; it belongs to the other table because
      # only one active batch per table is allowed (I-02 DB lock).
      second = create(:ingestion_batch, data_source: source, data_table: other_table, sync_job: sync_job)
      described_class.extract_and_stage!(batch)
      described_class.publish!(batch)
      first_content = analytics_row_count

      described_class.extract_and_stage!(second)
      second.update!(records_read: second.records_read + 1)

      expect { described_class.publish!(second) }.to raise_error(Ingestion::BatchPublisher::PublicationError)

      # The refusal propagates; the batch stays running for the retry policy
      # and the sync is only finalized when the batch dead-letters.
      expect(second.reload.status).to eq("running")
      expect(analytics_row_count).to eq(first_content)
      expect(sync_job.reload.status).to eq("running")
    end
  end

  describe "#finalize_sync!" do
    it "succeeds only when every batch of the sync succeeded, aggregating counters" do
      good = create(:ingestion_batch, data_source: source, data_table: data_table, sync_job: sync_job)
      bad = create(:ingestion_batch, data_source: source, data_table: other_table, sync_job: sync_job)
      good.update!(records_read: 10, records_written: 9, records_rejected: 1)
      bad.update!(records_read: 5, records_written: 5, records_rejected: 0)
      good.start!.transition_to!(:succeeded)

      described_class.finalize_sync!(good)
      expect(sync_job.reload.status).to eq("running")

      bad.start!.transition_to!(:failed)
      described_class.finalize_sync!(bad)

      expect(sync_job.reload.status).to eq("failed")
      expect(sync_job.records_read).to eq(15)
      expect(sync_job.records_written).to eq(14)
      expect(sync_job.records_rejected).to eq(1)
    end

    it "leaves the sync running while any batch is still active" do
      first = create(:ingestion_batch, data_source: source, data_table: data_table, sync_job: sync_job)
      create(:ingestion_batch, data_source: source, data_table: other_table, sync_job: sync_job)
      first.start!.transition_to!(:succeeded)

      described_class.finalize_sync!(first)

      expect(sync_job.reload.status).to eq("running")
    end
  end

  describe "#invalidate_query_cache!" do
    it "drops the cached results of datasets whose definitions reference the batch's table (Q-05)" do
      organization = source.organization
      referencing = create(:dataset, organization: organization, definition: { "source_tables" => [ data_table.id ] })
      unrelated = create(:dataset, organization: organization)
      [ referencing, unrelated ].each do |dataset|
        QueryEngine::CacheManager.fetch_or_execute(
          definition: QueryEngine::Definition.new({ "dataset" => dataset.slug }),
          dataset: dataset, organization: organization
        ) { { columns: [], rows: [], row_count: 0, truncated: false } }
      end

      described_class.invalidate_query_cache!(batch)

      expect(QueryEngine::CacheManager.count_for_dataset(referencing)).to eq(0)
      expect(QueryEngine::CacheManager.count_for_dataset(unrelated)).to eq(1)
    end
  end
end
