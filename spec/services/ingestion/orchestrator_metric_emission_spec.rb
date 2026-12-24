require "rails_helper"

# H-02 AC 4 — the §21.2 metrics are emitted on the real sync path, against
# the same local-database fixture the I-04 specs use, so the emission point
# is proven where it actually runs.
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
  let(:batch) { create(:ingestion_batch, data_source: source, data_table: data_table, sync_job: sync_job) }

  before { ConnectorTestDatabase.reset }

  def item_columns
    [
      { "name" => "id", "type" => "integer", "nullable" => false },
      { "name" => "name", "type" => "text", "nullable" => false },
      { "name" => "amount", "type" => "integer", "nullable" => false },
      { "name" => "updated_at", "type" => "timestamp without time zone", "nullable" => false }
    ]
  end

  it "emits rows_written and the per-source sync duration when a sync completes" do
    events = capture_metric_events do
      described_class.extract_and_stage!(batch)
      described_class.publish!(batch)
    end

    rows = metric_event(events, "ingestion.rows_written")
    expect(rows[:value]).to eq(ConnectorTestDatabase::ITEM_COUNT)
    expect(rows[:labels]).to include("data_source_id" => source.id.to_s,
                                     "data_table_id" => data_table.id.to_s)

    duration = metric_event(events, "ingestion.sync_duration_ms")
    expect(duration[:value]).to be_a(Numeric)
    expect(duration[:labels]).to include("data_source_id" => source.id.to_s, "status" => "succeeded")
  end

  it "emits a failure event when a batch is dead-lettered" do
    batch.start!

    events = capture_metric_events do
      described_class.fail_batch!(batch, RuntimeError.new("extract exploded"), stage: "extract")
    end

    failure = metric_event(events, "ingestion.batch_failed")
    expect(failure[:value]).to eq(1)
    expect(failure[:labels]).to include("data_source_id" => source.id.to_s, "stage" => "extract")
  end
end
