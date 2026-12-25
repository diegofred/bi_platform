require "rails_helper"

# H-05 — the SchemaManager helper every analytics index creation runs on:
# validated identifiers, deterministic names, idempotent creation (a
# re-publish finds the existing index instead of accumulating duplicates).
RSpec.describe Ingestion::SchemaManager do
  describe ".ensure_analytics_indexes!" do
    let(:qualified) { "analytics.idx_spec_table" }

    before do
      described_class.ensure_schemas!
      ActiveRecord::Base.connection.execute("DROP TABLE IF EXISTS #{qualified}")
      ActiveRecord::Base.connection.execute(
        "CREATE TABLE #{qualified} (id bigint NOT NULL, region text, ordered_at timestamptz)"
      )
    end

    after { ActiveRecord::Base.connection.execute("DROP TABLE IF EXISTS #{qualified}") }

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

    it "creates the named indexes over the validated columns" do
      described_class.ensure_analytics_indexes!(qualified, [
        { columns: [ "id" ], name: "uq_spec_pk", unique: true },
        { columns: [ "ordered_at" ], name: "idx_spec_cursor" },
        { columns: %w[region ordered_at], name: "idx_spec_dims" }
      ])

      expect(index_names_for(qualified)).to include("uq_spec_pk", "idx_spec_cursor", "idx_spec_dims")
      expect(index_definition_for(qualified, "uq_spec_pk")).to include("UNIQUE")
      expect(index_definition_for(qualified, "idx_spec_dims")).to include("(region, ordered_at)")
    end

    it "is idempotent: a repeated call does not duplicate indexes" do
      specs = [ { columns: [ "id" ], name: "uq_spec_pk", unique: true } ]
      described_class.ensure_analytics_indexes!(qualified, specs)
      described_class.ensure_analytics_indexes!(qualified, specs)

      expect(index_names_for(qualified).count("uq_spec_pk")).to eq(1)
    end

    it "skips specs without columns" do
      described_class.ensure_analytics_indexes!(qualified, [ { columns: [], name: "idx_empty" } ])

      expect(index_names_for(qualified)).not_to include("idx_empty")
    end

    it "rejects invalid column and index-name identifiers" do
      expect {
        described_class.ensure_analytics_indexes!(qualified, [ { columns: [ "id; DROP TABLE x" ], name: "idx_evil" } ])
      }.to raise_error(ArgumentError, /invalid identifier/)
      expect {
        described_class.ensure_analytics_indexes!(qualified, [ { columns: [ "id" ], name: "idx evil" } ])
      }.to raise_error(ArgumentError, /invalid identifier/)
    end
  end
end
