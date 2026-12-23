require "rails_helper"

# I-08 — end-to-end ingestion of a REST API source through the standard
# I-04 pipeline: the connector is built by the Importer with the tenant
# context's host allowlist (T-02/D-07), the stub API answers on the
# loopback address, and the batch machinery publishes typed analytics rows.
RSpec.describe "REST API source ingestion", type: :job do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }
  let(:source) do
    create(:data_source, organization:, adapter_type: "rest_api", name: "Items API",
                         configuration: {
                           "base_url" => "http://127.0.0.1:8377", "path" => "/items",
                           "pagination" => "page", "per_page" => 10
                         },
                         credentials: { "bearer_token" => "e2e-secret-token" })
  end
  let(:items_table) do
    create(:data_table, data_source: source, table_name: "items",
                        columns_metadata: item_columns, selected_for_ingestion: true)
  end

  def item_columns
    [
      { "name" => "id", "type" => "integer", "nullable" => false },
      { "name" => "name", "type" => "text", "nullable" => false },
      { "name" => "amount", "type" => "integer", "nullable" => false },
      { "name" => "updated_at", "type" => "timestamp without time zone", "nullable" => false }
    ]
  end

  def item_rows(count, offset)
    (1..count).map do |i|
      id = offset + i
      { "id" => id, "name" => "item #{id}", "amount" => id * 10,
        "updated_at" => "2026-01-01T00:#{format('%02d', id - 1)}:00Z" }
    end
  end

  def stub_pages
    stub_request(:get, %r{http://127\.0\.0\.1:8377/items})
      .with(query: hash_including("page" => "1"))
      .to_return(status: 200, body: { "data" => item_rows(10, 0) }.to_json)
    stub_request(:get, %r{http://127\.0\.0\.1:8377/items})
      .with(query: hash_including("page" => "2"))
      .to_return(status: 200, body: { "data" => item_rows(10, 10) }.to_json)
    stub_request(:get, %r{http://127\.0\.0\.1:8377/items})
      .with(query: hash_including("page" => "3"))
      .to_return(status: 200, body: { "data" => item_rows(5, 20) }.to_json)
  end

  before do
    create(:membership, organization:, user: admin, role: "admin")
    organization.connector_host_allowlist = [ "127.0.0.1" ]
    organization.save!
    items_table
    stub_pages
  end

  def run_sync
    perform_enqueued_jobs { SyncDataSourceJob.perform_now(organization.id, source.id, admin.id) }
  end

  def analytics_rows
    target = Ingestion::SchemaManager.analytics_table_name(items_table)
    ActiveRecord::Base.connection.select_all(
      "SELECT * FROM #{Ingestion::SchemaManager.quoted_table_name(target)} ORDER BY id"
    ).to_a
  end

  it "publishes the stub API content with counters matching the source (I-08 AC 1)" do
    run_sync

    expect(analytics_rows.size).to eq(25)
    expect(analytics_rows.first).to include("id" => 1, "name" => "item 1", "amount" => 10)
    batch = IngestionBatch.where(data_table_id: items_table.id).order(:id).last
    expect(batch.status).to eq("succeeded")
    expect(batch.records_read).to eq(25)
    expect(batch.records_written).to eq(25)
    expect(batch.records_rejected).to eq(0)
    sync_job = SyncJob.order(:id).last
    expect(sync_job.status).to eq("succeeded")
    expect(sync_job.records_read).to eq(25)
  end

  it "is idempotent: a second sync leaves the analytics content unchanged" do
    run_sync
    first_rows = analytics_rows

    run_sync

    expect(analytics_rows).to eq(first_rows)
    expect(IngestionBatch.order(:id).last.status).to eq("succeeded")
  end

  it "discovers the collection schema into a DataTable (D-05 wiring)" do
    source.data_tables.destroy_all

    perform_enqueued_jobs do
      DiscoverDataSourceSchemaJob.perform_now(organization.id, source.id, admin.id)
    end

    table = source.data_tables.reload.find_by(table_name: "items")
    expect(table).to be_present
    expect(table.columns_metadata.map { |column| column["name"] })
      .to contain_exactly("id", "name", "amount", "updated_at")
    expect(table.columns_metadata.detect { |column| column["name"] == "amount" }["type"])
      .to eq("integer")
  end
end
