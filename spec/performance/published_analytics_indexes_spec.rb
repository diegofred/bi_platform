require "rails_helper"

# H-05 — the indexes a published ingestion table carries (AC 2: indexes on
# the primary-key and cursor columns used by incremental sync; the
# primary-key columns of full-refresh tables for join/lookup shapes).
RSpec.describe Ingestion::BatchPublisher do
  let(:data_source) { create(:data_source) }
  let(:columns_metadata) do
    [
      { "name" => "id", "type" => "integer", "nullable" => false },
      { "name" => "region", "type" => "text", "nullable" => true },
      { "name" => "updated_at", "type" => "timestamp without time zone", "nullable" => false }
    ]
  end
  let(:data_table) do
    create(:data_table, data_source: data_source, columns_metadata: columns_metadata,
                        sync_strategy: sync_strategy, sync_configuration: sync_configuration,
                        primary_key_metadata: [ "id" ])
  end
  let(:sync_strategy) { "full_refresh" }
  let(:sync_configuration) { {} }
  let(:batch) { create(:ingestion_batch, data_source: data_source, data_table: data_table).start! }
  let(:publisher) { described_class.new(batch) }
  let(:target) { Ingestion::SchemaManager.analytics_table_name(data_table) }

  def stage_and_publish!(rows)
    Ingestion::SchemaManager.create_staging_table(batch)
    counts = publisher.stage_rows(rows)
    batch.update!(records_read: rows.size, records_written: counts[:written],
                  records_rejected: counts[:rejected])
    publisher.publish!
  end

  def index_names_for(qualified_name)
    schema, table = qualified_name.split(".")
    ActiveRecord::Base.connection.select_values(
      "SELECT indexname FROM pg_indexes WHERE schemaname = '#{schema}' AND tablename = '#{table}'"
    )
  end

  def index_definition_for(qualified_name, name)
    schema, table = qualified_name.split(".")
    ActiveRecord::Base.connection.select_value(
      "SELECT indexdef FROM pg_indexes WHERE schemaname = '#{schema}' AND tablename = '#{table}' " \
      "AND indexname = '#{name}'"
    )
  end

  describe "full-refresh publication" do
    it "indexes the primary-key columns (non-unique) and no cursor column" do
      stage_and_publish!([ { "id" => 1, "region" => "north", "updated_at" => "2026-01-01 00:00:00" } ])

      names = index_names_for(target)
      expect(names).to include("idx_dt#{data_table.id}_pk")
      expect(names).not_to include("idx_dt#{data_table.id}_cursor")
      expect(index_definition_for(target, "idx_dt#{data_table.id}_pk")).not_to include("UNIQUE")
    end

    it "creates no primary-key index when the table has no primary-key metadata" do
      data_table.update!(primary_key_metadata: [])
      stage_and_publish!([ { "id" => 1, "region" => "north", "updated_at" => "2026-01-01 00:00:00" } ])

      expect(index_names_for(target)).to be_empty
    end
  end

  describe "incremental publication (I-05 path)" do
    let(:sync_strategy) { "incremental" }
    let(:sync_configuration) { { "cursor_column" => "updated_at" } }

    it "indexes the primary-key (unique) and cursor columns (AC 2)" do
      stage_and_publish!([ { "id" => 1, "region" => "north", "updated_at" => "2026-01-01 00:00:00" } ])

      names = index_names_for(target)
      expect(names).to include("uq_dt#{data_table.id}_pk", "idx_dt#{data_table.id}_cursor")
      expect(index_definition_for(target, "uq_dt#{data_table.id}_pk")).to include("UNIQUE")
      expect(index_definition_for(target, "idx_dt#{data_table.id}_cursor")).to include("(updated_at)")
    end

    it "is idempotent across repeated publishes" do
      rows = [ { "id" => 1, "region" => "north", "updated_at" => "2026-01-01 00:00:00" } ]
      stage_and_publish!(rows)
      stage_and_publish!(rows)

      expect(index_names_for(target).count("idx_dt#{data_table.id}_cursor")).to eq(1)
      expect(index_names_for(target).count("uq_dt#{data_table.id}_pk")).to eq(1)
    end
  end
end
