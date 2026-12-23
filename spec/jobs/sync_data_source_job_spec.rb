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

  it "skips incremental tables and records them in the metadata (I-05 owns them)" do
    items_table.update!(
      sync_strategy: "incremental",
      sync_configuration: { "cursor_column" => "id" }
    )

    perform

    sync_job = SyncJob.order(:id).last
    expect(sync_job.metadata["tables_skipped"]).to include({ "id" => items_table.id, "table" => "connector_items" })
    expect(IngestionBatch.where(sync_job_id: sync_job.id, data_table_id: items_table.id)).to be_empty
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
end
