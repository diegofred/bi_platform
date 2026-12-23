require "rails_helper"

RSpec.describe IngestionReliable, type: :job do
  let(:admin) { create(:user) }
  let(:source) do
    create(:data_source, adapter_type: "postgresql",
                         configuration: ConnectorTestDatabase.reader_configuration,
                         credentials: ConnectorTestDatabase.reader_credentials)
  end
  let(:data_table) do
    create(:data_table, data_source: source, table_name: "connector_items",
                        columns_metadata: item_columns, selected_for_ingestion: true)
  end
  let(:sync_job) { create(:sync_job, data_source: source).start! }
  let(:batch) { create(:ingestion_batch, data_source: source, data_table: data_table, sync_job: sync_job) }

  before do
    create(:membership, organization: source.organization, user: admin, role: "admin")
    ConnectorTestDatabase.reset
  end

  def item_columns
    [
      { "name" => "id", "type" => "integer", "nullable" => false },
      { "name" => "name", "type" => "text", "nullable" => false },
      { "name" => "amount", "type" => "integer", "nullable" => false },
      { "name" => "updated_at", "type" => "timestamp without time zone", "nullable" => false }
    ]
  end

  def analytics_row_count(table = data_table)
    target = Ingestion::SchemaManager.analytics_table_name(table)
    return 0 unless Ingestion::SchemaManager.table_exists?(target)

    ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM #{Ingestion::SchemaManager.quoted_table_name(target)}"
    ).to_i
  end

  def staging_exists?(batch)
    Ingestion::SchemaManager.table_exists?(Ingestion::SchemaManager.staging_table_name(batch))
  end

  # The retry chain is drained by the test adapter inside
  # perform_enqueued_jobs: every retried execution is performed immediately
  # (with its serialized execution counters), so the policy's real chain —
  # not a simulation — reaches the dead-letter state.
  def drain_retry_chain(&)
    perform_enqueued_jobs(&)
  end

  # Every extraction attempt fails with a message that carries credential
  # material, so the dead-letter assertions can prove sanitization.
  def failure_message
    "extract exploded password=#{ConnectorTestDatabase::PASSWORD}"
  end

  def stub_failing_connector!
    failing = Class.new(Connectors::Postgresql) do
      class << self
        attr_accessor :message
      end

      def extract(table:, **)
        raise self.class.message
      end
    end
    failing.message = failure_message
    allow(Connectors::Registry).to receive(:resolve).with("postgresql").and_return(failing)
  end

  # Cancels the given record right after the first connector batch has been
  # processed, so the next cooperative check (before batch 2) sees it.
  def cancel_after_first_connector_batch!(record)
    connector_class = Class.new(Connectors::Postgresql) do
      class << self
        attr_accessor :hook
      end

      def extract(table:, **)
        super(table: table, batch_size: 10) do |rows|
          yield rows
          self.class.hook&.call
        end
      end
    end
    fired = false
    connector_class.hook = lambda do
      unless fired
        fired = true
        record.transition_to!(:cancelled)
      end
    end
    allow(Connectors::Registry).to receive(:resolve).with("postgresql").and_return(connector_class)
  end

  describe "retry with backoff and dead-letter (I-09 AC 1)" do
    it "retries a failing extraction with exponential backoff, keeping the batch active" do
      stub_failing_connector!

      expect { IngestDataTableJob.perform_now(batch.id) }.not_to raise_error

      # The batch stays running across attempts: the I-02 lock keeps
      # duplicate syncs of the same table out while the retry is pending.
      expect(batch.reload.status).to eq("running")
      retry_payload = enqueued_jobs.last
      expect(retry_payload[:job]).to eq(IngestDataTableJob)
      # First backoff: BASE_BACKOFF_S * 1² = 5s (no jitter on a proc wait).
      expect(Time.at(retry_payload[:at])).to be_within(2.seconds).of(5.seconds.from_now)
    end

    it "increases the backoff on the second attempt" do
      stub_failing_connector!
      IngestDataTableJob.perform_now(batch.id)

      retried = IngestDataTableJob.deserialize(enqueued_jobs.last)
      expect { retried.perform_now }.not_to raise_error

      second_payload = enqueued_jobs.last
      # Second backoff: BASE_BACKOFF_S * 2² = 20s.
      expect(Time.at(second_payload[:at])).to be_within(2.seconds).of(20.seconds.from_now)
    end

    it "reaches the terminal failed state after the configured max attempts" do
      stub_failing_connector!
      drain_retry_chain { IngestDataTableJob.perform_now(batch.id) }

      expect(batch.reload.status).to eq("failed")
      expect(batch.error_details["stage"]).to eq("extract")
      expect(batch.error_details["error"]).to include("extract exploded")
      # The safe error summary never carries credential material (AC 4).
      expect(batch.error_details["error"]).not_to include(ConnectorTestDatabase::PASSWORD)
      expect(staging_exists?(batch)).to be(false)
    end

    it "makes the terminal failure visible in the sync history with a safe error summary (AC 4)" do
      stub_failing_connector!
      drain_retry_chain { IngestDataTableJob.perform_now(batch.id) }

      expect(sync_job.reload.status).to eq("failed")
      expect(sync_job.error_summary).to include("extract exploded")
      expect(sync_job.error_summary).not_to include(ConnectorTestDatabase::PASSWORD)
      expect(sync_job.completed_at).to be_present
    end

    it "completes successfully when a transient failure recovers on retry" do
      # The first attempt fails before yielding; the retry re-runs the
      # re-entrant load from a clean table set and publishes.
      flaky = Class.new(Connectors::Postgresql) do
        class << self
          attr_accessor :recovered
        end

        def extract(table:, **)
          return super if self.class.recovered

          self.class.recovered = true
          raise "transient failure"
        end
      end
      allow(Connectors::Registry).to receive(:resolve).with("postgresql").and_return(flaky)

      drain_retry_chain { IngestDataTableJob.perform_now(batch.id) }

      expect(batch.reload.status).to eq("succeeded")
      expect(batch.records_read).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(analytics_row_count).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(sync_job.reload.status).to eq("succeeded")
    end
  end

  describe "cancellation between batches (I-09 AC 2)" do
    it "stops the load between batches and keeps the previous analytics intact" do
      # Seed the analytics content with a completed previous batch (a
      # running sync would block a SyncDataSourceJob run).
      previous_sync = create(:sync_job, data_source: source).start!
      previous_batch = create(:ingestion_batch, data_source: source, data_table: data_table,
                                                sync_job: previous_sync)
      Ingestion::Orchestrator.extract_and_stage!(previous_batch)
      Ingestion::Orchestrator.publish!(previous_batch)
      expect(analytics_row_count).to eq(ConnectorTestDatabase::ITEM_COUNT)

      cancel_after_first_connector_batch!(batch)
      expect { IngestDataTableJob.perform_now(batch.id) }.not_to raise_error

      expect(batch.reload.status).to eq("cancelled")
      expect(batch.error_details["stage"]).to eq("extract")
      expect(batch.error_details["error"]).to eq("ingestion cancelled")
      expect(analytics_row_count).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(staging_exists?(batch)).to be(false)
      expect(sync_job.reload.status).to eq("failed")
    end

    it "stops the load when the parent sync was cancelled between batches" do
      cancel_after_first_connector_batch!(sync_job)
      expect { IngestDataTableJob.perform_now(batch.id) }.not_to raise_error

      expect(batch.reload.status).to eq("cancelled")
      expect(sync_job.reload.status).to eq("cancelled")
      expect(analytics_row_count).to eq(0)
      expect(staging_exists?(batch)).to be(false)
    end

    it "stops at the publish stage boundary when the sync was cancelled meanwhile" do
      Ingestion::Orchestrator.extract_and_stage!(batch)
      expect(batch.reload.status).to eq("running")

      sync_job.transition_to!(:cancelled)
      expect { NormalizeIngestionBatchJob.perform_now(batch.id) }.not_to raise_error

      expect(batch.reload.status).to eq("cancelled")
      expect(batch.error_details["stage"]).to eq("publish")
      expect(analytics_row_count).to eq(0)
      expect(staging_exists?(batch)).to be(false)
    end
  end

  describe "duplicate sync protection (I-09 AC 3)" do
    it "no-ops a second sync of the same source while one is running (I-02 lock)" do
      running = create(:sync_job, data_source: source).start!

      expect { SyncDataSourceJob.perform_now(source.organization_id, source.id, admin.id) }
        .not_to change(SyncJob, :count)
      expect(IngestionBatch.count).to eq(0)
      expect(running.reload.status).to eq("running")
    end
  end
end
