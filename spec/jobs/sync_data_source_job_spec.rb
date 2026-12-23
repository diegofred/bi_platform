require "rails_helper"

RSpec.describe SyncDataSourceJob, type: :job do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }
  let(:source) do
    create(:data_source, organization:, adapter_type: "postgresql",
                         configuration: ConnectorTestDatabase.reader_configuration,
                         credentials: ConnectorTestDatabase.reader_credentials)
  end
  let(:items_table) do
    create(:data_table, data_source: source, table_name: "connector_items",
                        columns_metadata: item_columns, selected_for_ingestion: true)
  end
  let(:lookup_table) do
    create(:data_table, data_source: source, table_name: "connector_lookup",
                        columns_metadata: lookup_columns, selected_for_ingestion: true)
  end

  before do
    create(:membership, organization:, user: admin, role: "admin")
    ConnectorTestDatabase.reset
    items_table
    lookup_table
  end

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

  def perform(organization_id = organization.id, data_source_id = source.id,
              user_id = admin.id, data_table_ids = [])
    described_class.perform_now(organization_id, data_source_id, user_id, data_table_ids)
  end

  it "creates a running SyncJob with one pending batch per selected full-refresh table" do
    perform

    sync_job = SyncJob.order(:id).last
    expect(sync_job.status).to eq("running")
    expect(sync_job.data_source_id).to eq(source.id)
    expect(sync_job.metadata["strategy"]).to eq("full_refresh")
    expect(sync_job.metadata["tables_selected"]).to contain_exactly(items_table.id, lookup_table.id)
    expect(IngestionBatch.where(sync_job_id: sync_job.id).count).to eq(2)
    expect(IngestDataTableJob).to have_been_enqueued.with(kind_of(Integer)).exactly(:twice)
  end

  it "syncs only the explicitly selected tables when ids are passed" do
    perform(organization.id, source.id, admin.id, [ items_table.id ])

    sync_job = SyncJob.order(:id).last
    expect(sync_job.metadata["tables_selected"]).to eq([ items_table.id ])
    expect(IngestionBatch.where(sync_job_id: sync_job.id).count).to eq(1)
  end

  it "selects incremental tables with primary key metadata and starts them at the checkpoint (I-05)" do
    items_table.update!(
      sync_strategy: "incremental",
      sync_configuration: { "cursor_column" => "updated_at" },
      primary_key_metadata: [ "id" ]
    )

    perform(organization.id, source.id, admin.id, [ items_table.id ])

    sync_job = SyncJob.order(:id).last
    expect(sync_job.metadata["strategy"]).to eq("incremental")
    expect(sync_job.metadata["tables_selected"]).to eq([ items_table.id ])
    batch = IngestionBatch.order(:id).last
    expect(batch.data_table_id).to eq(items_table.id)
    expect(batch.source_cursor).to eq({}) # first incremental run reads the full table
  end

  it "skips an incremental table without primary key metadata and records the reason (I-05)" do
    items_table.update!(
      sync_strategy: "incremental",
      sync_configuration: { "cursor_column" => "updated_at" }
    )

    perform

    sync_job = SyncJob.order(:id).last
    expect(sync_job.metadata["tables_skipped"]).to include(
      { "id" => items_table.id, "table" => "connector_items",
        "reason" => "incremental sync requires primary key metadata" }
    )
    expect(IngestionBatch.where(data_table_id: items_table.id)).to be_empty
  end

  it "cancels the sync when no table can be ingested" do
    items_table.update!(selected_for_ingestion: false)
    lookup_table.update!(selected_for_ingestion: false)

    perform

    expect(SyncJob.order(:id).last.status).to eq("cancelled")
    expect(IngestionBatch.count).to eq(0)
  end

  it "no-ops when a sync is already active for the source (I-02 DB lock)" do
    create(:sync_job, data_source: source, status: "running")

    expect { perform }.not_to change(SyncJob, :count)
    expect(IngestionBatch.count).to eq(0)
  end

  it "no-ops for a source of another organization (cross-tenant)" do
    foreign_source = create(:data_source)

    expect { perform(organization.id, foreign_source.id, admin.id) }.not_to change(SyncJob, :count)
  end

  it "no-ops when the requesting user is only a viewer" do
    viewer = create(:user)
    create(:membership, organization:, user: viewer, role: "viewer")

    expect { perform(organization.id, source.id, viewer.id) }.not_to change(SyncJob, :count)
  end

  it "no-ops when the requesting user's membership was revoked" do
    Membership.find_by(user: admin, organization:).destroy!

    expect { perform }.not_to change(SyncJob, :count)
  end

  describe "end-to-end full refresh (I-04 AC 1, 2, 4)" do
    def run_sync
      perform_enqueued_jobs { perform }
    end

    def analytics_rows
      target = Ingestion::SchemaManager.analytics_table_name(items_table)
      ActiveRecord::Base.connection.select_all(
        "SELECT * FROM #{Ingestion::SchemaManager.quoted_table_name(target)} ORDER BY id"
      ).to_a
    end

    it "publishes the source content with counters matching the source row count" do
      run_sync

      expect(analytics_rows.size).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(analytics_rows.first).to include("id" => 1, "name" => "item 1", "amount" => 10)
      batch = IngestionBatch.where(data_table_id: items_table.id).order(:id).last
      expect(batch.status).to eq("succeeded")
      expect(batch.records_read).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(batch.records_written).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(batch.records_rejected).to eq(0)
      sync_job = SyncJob.order(:id).last
      expect(sync_job.status).to eq("succeeded")
      # The sync aggregates both selected tables: 25 connector_items rows + 1 connector_lookup row.
      expect(sync_job.records_read).to eq(ConnectorTestDatabase::ITEM_COUNT + 1)
      expect(sync_job.records_written).to eq(ConnectorTestDatabase::ITEM_COUNT + 1)
      expect(sync_job.records_rejected).to eq(0)
    end

    it "is idempotent: syncing twice produces identical analytics content (no duplicates)" do
      run_sync
      first_rows = analytics_rows
      first_sync_count = SyncJob.count

      run_sync

      expect(analytics_rows).to eq(first_rows)
      expect(SyncJob.count).to eq(first_sync_count + 1)
      expect(IngestionBatch.order(:id).last.status).to eq("succeeded")
    end

    it "updates last_synced_at and keeps the sync history queryable" do
      expect { run_sync }.to change { source.reload.last_synced_at }.from(nil)

      run_sync

      history = SyncJob.order(:id)
      expect(history.count).to eq(2)
      expect(history.pluck(:status)).to eq(%w[succeeded succeeded])
      expect(history.pluck(:started_at).compact.size).to eq(2)
      expect(history.pluck(:completed_at).compact.size).to eq(2)
      expect(IngestionBatch.order(:id).pluck(:status)).to eq(%w[succeeded succeeded succeeded succeeded])
    end
  end

  describe "end-to-end incremental sync (I-05)" do
    def run_sync
      perform_enqueued_jobs { perform(organization.id, source.id, admin.id, [ items_table.id ]) }
    end

    def analytics_rows
      target = Ingestion::SchemaManager.analytics_table_name(items_table)
      ActiveRecord::Base.connection.select_all(
        "SELECT * FROM #{Ingestion::SchemaManager.quoted_table_name(target)} ORDER BY id"
      ).to_a
    end

    # Mutates the local PG fixture directly (the connector is read-only, so
    # the pipeline itself never writes to the source).
    def mutate_fixture
      pg = PG.connect(dbname: ConnectorTestDatabase::DATABASE)
      yield pg
    ensure
      pg&.close
    end

    def add_and_update_source_rows
      mutate_fixture do |pg|
        3.times do |i|
          pg.exec_params(
            "INSERT INTO connector_items (name, amount, updated_at) VALUES ($1, $2, $3)",
            [ "item #{26 + i}", 1000 + i, Time.utc(2026, 1, 1, 1, i) ]
          )
        end
        pg.exec_params(
          "UPDATE connector_items SET name = $1, amount = $2, updated_at = $3 WHERE id = 1",
          [ "item 1 revised", 999, Time.utc(2026, 1, 1, 1, 3) ]
        )
      end
    end

    # Injects a publication failure into every publisher built from now on
    # (the orchestrator also builds one to discard staging, which stays real).
    def fail_next_publication!
      allow(Ingestion::BatchPublisher).to receive(:new).and_wrap_original do |original, batch|
        publisher = original.call(batch)
        allow(publisher).to receive(:publish!).and_raise("injected publish failure")
        publisher
      end
    end

    before do
      items_table.update!(
        sync_strategy: "incremental",
        sync_configuration: { "cursor_column" => "updated_at" },
        primary_key_metadata: [ "id" ]
      )
    end

    it "ingests all rows on the first run and only new/updated rows on the second (AC 1)" do
      run_sync

      first = IngestionBatch.order(:id).last
      expect(first.status).to eq("succeeded")
      expect(first.records_read).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(analytics_rows.size).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(first.source_cursor["column"]).to eq("updated_at")
      expect(first.source_cursor["value"]).to be_present

      add_and_update_source_rows
      run_sync

      second = IngestionBatch.order(:id).last
      expect(second.records_read).to eq(4)
      expect(second.records_written).to eq(4)
      expect(second.source_cursor["start"]).to eq(first.reload.source_cursor["value"])
      rows = analytics_rows
      expect(rows.size).to eq(ConnectorTestDatabase::ITEM_COUNT + 3)
      expect(rows.count { |row| row["id"] == 1 }).to eq(1)
      expect(rows.first).to include("name" => "item 1 revised", "amount" => 999)
      expect(rows.last).to include("id" => 28, "name" => "item 28")
    end

    it "a failed run does not advance the checkpoint; the retry re-reads the same window without duplicating (AC 2)" do
      run_sync
      add_and_update_source_rows

      fail_next_publication!
      run_sync

      failed = IngestionBatch.order(:id).last
      expect(failed.status).to eq("failed")
      expect(SyncJob.order(:id).last.status).to eq("failed")
      expect(analytics_rows.size).to eq(ConnectorTestDatabase::ITEM_COUNT)

      allow(Ingestion::BatchPublisher).to receive(:new).and_call_original
      run_sync

      retried = IngestionBatch.order(:id).last
      expect(retried.status).to eq("succeeded")
      expect(retried.records_read).to eq(4)
      rows = analytics_rows
      expect(rows.size).to eq(ConnectorTestDatabase::ITEM_COUNT + 3)
      expect(rows.count { |row| row["id"] == 1 }).to eq(1)
      expect(rows.first).to include("name" => "item 1 revised")
    end

    it "re-running with the same cursor is safe (AC 3)" do
      run_sync
      rows_after_first = analytics_rows

      run_sync

      expect(IngestionBatch.order(:id).last.records_read).to eq(0)
      expect(analytics_rows).to eq(rows_after_first)
    end
  end
end
