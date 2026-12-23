require "rails_helper"

RSpec.describe Ingestion::SchemaManager do
  let(:organization) { create(:organization) }
  let(:data_source) { create(:data_source, organization: organization) }
  let(:data_table) do
    create(:data_table, data_source: data_source, columns_metadata: columns_metadata)
  end
  let(:batch) { create(:ingestion_batch, data_source: data_source, data_table: data_table) }
  let(:columns_metadata) do
    [
      { "name" => "id", "type" => "integer", "nullable" => false },
      { "name" => "name", "type" => "character varying", "nullable" => true },
      { "name" => "updated_at", "type" => "timestamp with time zone", "nullable" => false }
    ]
  end

  def columns_of(qualified_name)
    schema, table = qualified_name.split(".", 2)
    ActiveRecord::Base.connection.select_all(<<~SQL).to_a
      SELECT column_name, data_type, is_nullable
      FROM information_schema.columns
      WHERE table_schema = '#{schema}' AND table_name = '#{table}'
      ORDER BY ordinal_position
    SQL
  end

  describe "naming conventions" do
    it "keys raw tables by source and batch, staging by batch, analytics by data table" do
      expect(described_class.raw_table_name(batch)).to eq("raw.s#{data_source.id}_b#{batch.id}")
      expect(described_class.staging_table_name(batch)).to eq("staging.b#{batch.id}")
      expect(described_class.analytics_table_name(data_table)).to eq("analytics.dt#{data_table.id}")
    end
  end

  describe "ensure_schemas!" do
    it "creates the raw, staging and analytics schemas" do
      described_class.ensure_schemas!

      schemas = ActiveRecord::Base.connection.select_values(
        "SELECT schema_name FROM information_schema.schemata"
      )
      expect(schemas).to include(*%w[raw staging analytics])
    end
  end

  describe "create_raw_table (AC 1)" do
    it "creates a raw table whose provenance columns are NOT NULL" do
      name = described_class.create_raw_table(batch)

      expect(described_class.table_exists?(name)).to be(true)
      expect(columns_of(name)).to contain_exactly(
        hash_including("column_name" => "data_source_id", "is_nullable" => "NO"),
        hash_including("column_name" => "ingestion_batch_id", "is_nullable" => "NO"),
        hash_including("column_name" => "extracted_at", "is_nullable" => "NO"),
        hash_including("column_name" => "payload", "data_type" => "jsonb", "is_nullable" => "NO")
      )
    end
  end

  describe "create_staging_table (AC 2)" do
    it "creates typed columns from the discovered metadata, honoring nullability" do
      name = described_class.create_staging_table(batch)

      expect(columns_of(name)).to contain_exactly(
        hash_including("column_name" => "id", "data_type" => "integer", "is_nullable" => "NO"),
        hash_including("column_name" => "name", "data_type" => "text", "is_nullable" => "YES"),
        hash_including("column_name" => "updated_at", "data_type" => "timestamp with time zone", "is_nullable" => "NO")
      )
    end

    it "degrades unknown source types to text" do
      data_table.update!(columns_metadata: [ { "name" => "mystery", "type" => "weird_type", "nullable" => true } ])

      name = described_class.create_staging_table(batch)

      expect(columns_of(name)).to contain_exactly(
        hash_including("column_name" => "mystery", "data_type" => "text")
      )
    end

    it "rejects a column name that is not a safe identifier" do
      data_table.update!(columns_metadata: [ { "name" => "total; drop table x", "type" => "integer" } ])

      expect { described_class.create_staging_table(batch) }.to raise_error(ArgumentError)
    end

    it "raises when the data table has no column metadata" do
      data_table.update!(columns_metadata: [])

      expect { described_class.create_staging_table(batch) }.to raise_error(ArgumentError, /no column metadata/)
    end
  end

  describe "table_exists? and drop_table" do
    it "reports existence and drops the table" do
      name = described_class.create_staging_table(batch)

      expect { described_class.drop_table(name) }.to change {
        described_class.table_exists?(name)
      }.from(true).to(false)
    end

    it "refuses names outside the storage schemas or with unsafe table parts" do
      expect { described_class.table_exists?("public.users") }.to raise_error(ArgumentError)
      expect { described_class.table_exists?("analytics.dt1; drop table x") }.to raise_error(ArgumentError)
      expect { described_class.drop_table("evil.b1") }.to raise_error(ArgumentError)
    end
  end
end
