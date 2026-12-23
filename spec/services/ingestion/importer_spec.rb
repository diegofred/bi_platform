require "rails_helper"

RSpec.describe Ingestion::Importer do
  let(:source) do
    create(:data_source, adapter_type: "postgresql",
                         configuration: ConnectorTestDatabase.reader_configuration,
                         credentials: ConnectorTestDatabase.reader_credentials)
  end
  let(:data_table) do
    create(:data_table, data_source: source, table_name: "connector_items",
                        columns_metadata: item_columns, selected_for_ingestion: true)
  end
  let(:batch) do
    create(:ingestion_batch, data_source: source, data_table: data_table).start!
  end
  let(:importer) { described_class.new(batch) }

  before { ConnectorTestDatabase.reset }

  def item_columns
    [
      { "name" => "id", "type" => "integer", "nullable" => false },
      { "name" => "name", "type" => "text", "nullable" => false },
      { "name" => "amount", "type" => "integer", "nullable" => false },
      { "name" => "updated_at", "type" => "timestamp without time zone", "nullable" => false }
    ]
  end

  def table_rows(qualified_name)
    ActiveRecord::Base.connection.select_all(
      "SELECT * FROM #{Ingestion::SchemaManager.quoted_table_name(qualified_name)}"
    ).to_a
  end

  describe "#load!" do
    it "streams the source into raw and staging and persists the counters (I-04 AC 2)" do
      result = importer.load!

      expect(result).to eq(
        records_read: ConnectorTestDatabase::ITEM_COUNT,
        records_written: ConnectorTestDatabase::ITEM_COUNT,
        records_rejected: 0
      )
      expect(batch.reload.records_read).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(Ingestion::SchemaManager.table_exists?(Ingestion::SchemaManager.raw_table_name(batch))).to be(true)
      expect(Ingestion::SchemaManager.table_exists?(Ingestion::SchemaManager.staging_table_name(batch))).to be(true)
    end

    it "writes raw rows with the provenance columns of plan §5.2" do
      importer.load!

      raw = table_rows(Ingestion::SchemaManager.raw_table_name(batch))
      expect(raw.size).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(raw.first).to include(
        "data_source_id" => source.id,
        "ingestion_batch_id" => batch.id,
        "payload" => a_string_including('"name": "item 1"')
      )
      expect(raw.first["extracted_at"]).to be_present
    end

    it "stages typed rows matching the source content" do
      importer.load!

      staged = table_rows(Ingestion::SchemaManager.staging_table_name(batch))
      expect(staged.size).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(staged.first).to include("id" => 1, "name" => "item 1", "amount" => 10)
    end

    it "is re-entrant: a second load! restarts from a clean table set (idempotency)" do
      importer.load!
      importer.load!

      expect(table_rows(Ingestion::SchemaManager.raw_table_name(batch)).size)
        .to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(table_rows(Ingestion::SchemaManager.staging_table_name(batch)).size)
        .to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(batch.reload.records_read).to eq(ConnectorTestDatabase::ITEM_COUNT)
    end

    it "leaves source_cursor empty for a full-refresh table (I-05)" do
      importer.load!

      expect(batch.reload.source_cursor).to eq({})
    end

    it "closes the connector connection after the run" do
      connector = Connectors::Registry.resolve("postgresql")
                                      .new(ConnectorTestDatabase.reader_configuration,
                                           ConnectorTestDatabase.reader_credentials)
      allow(Connectors::Registry).to receive(:resolve).with("postgresql").and_return(Connectors::Postgresql)
      allow(Connectors::Postgresql).to receive(:new).and_return(connector)
      allow(connector).to receive(:close).and_call_original

      importer.load!

      expect(connector).to have_received(:close)
    end
  end

  describe "#load! with an incremental table (I-05)" do
    let(:data_table) do
      create(:data_table, data_source: source, table_name: "connector_items",
                          columns_metadata: item_columns, selected_for_ingestion: true,
                          sync_strategy: "incremental",
                          sync_configuration: { "cursor_column" => "updated_at" },
                          primary_key_metadata: [ "id" ])
    end

    it "reads the full table on the first run and records the cursor it reached" do
      importer.load!

      expect(batch.reload.records_read).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(batch.source_cursor["column"]).to eq("updated_at")
      expect(batch.source_cursor["value"]).to include("00:24")
      expect(batch.source_cursor["start"]).to be_nil
    end

    it "reads only the rows after the batch's starting checkpoint" do
      batch.update!(source_cursor: { "column" => "updated_at", "value" => "2026-01-01 00:05:00" })
      importer.load!

      # item 6 carries updated_at 00:05:00; the window is strictly after it.
      expect(batch.reload.records_read).to eq(19)
      expect(batch.source_cursor["start"]).to eq("2026-01-01 00:05:00")
      expect(batch.source_cursor["value"]).to include("00:24")
    end

    it "re-entrant load! re-reads the same window after the cursor advanced" do
      batch.update!(source_cursor: { "column" => "updated_at", "value" => "2026-01-01 00:05:00" })
      importer.load!
      importer.load!

      expect(batch.reload.records_read).to eq(19)
      expect(table_rows(Ingestion::SchemaManager.staging_table_name(batch)).size).to eq(19)
    end

    it "keeps the checkpoint unchanged when no rows are read" do
      batch.update!(source_cursor: { "column" => "updated_at", "value" => "2026-01-01 23:59:00" })
      importer.load!

      expect(batch.reload.records_read).to eq(0)
      expect(batch.source_cursor["value"]).to eq("2026-01-01 23:59:00")
    end
  end
end
