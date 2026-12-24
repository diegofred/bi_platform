require "rails_helper"

RSpec.describe DataModeling::DatasetPreview do
  let(:organization) { create(:organization) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  def quoted_table
    Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")
  end

  # Stands in for a successful S-04 materialization: the published table has
  # exactly the columns the version's schema snapshot defines (the recorded
  # S-04 rule), filled with a few deterministic rows.
  def stub_materialized_table!(rows: 3)
    Ingestion::SchemaManager.ensure_schemas!
    ActiveRecord::Base.connection.execute(<<~SQL)
      CREATE TABLE #{quoted_table} (
        id integer,
        name text,
        amount integer,
        active boolean,
        updated_at timestamp
      )
    SQL
    rows.times do |i|
      ActiveRecord::Base.connection.execute(
        "INSERT INTO #{quoted_table} (id, name, amount, active, updated_at) " \
        "VALUES (#{i + 1}, 'item #{i + 1}', #{(i + 1) * 10}, true, '2026-01-01 00:0#{i}:00')"
      )
    end
  end

  after { ActiveRecord::Base.connection.execute("DROP TABLE IF EXISTS #{quoted_table}") }

  describe "#call" do
    it "returns the snapshot columns and the sample rows as string-keyed hashes" do
      stub_materialized_table!

      result = described_class.new(dataset).call

      expect(result[:columns]).to eq(%w[id name amount active updated_at])
      expect(result[:rows].first).to include("id" => 1, "name" => "item 1", "amount" => 10)
      expect(result[:rows].size).to eq(3)
      expect(result[:limit]).to eq(described_class::DEFAULT_LIMIT)
    end

    it "respects the requested limit and caps it at MAX_LIMIT" do
      stub_materialized_table!

      expect(described_class.new(dataset, limit: 2).call[:rows].size).to eq(2)
      expect(described_class.new(dataset, limit: 500).call[:limit]).to eq(described_class::MAX_LIMIT)
    end

    it "falls back to the default limit for a non-numeric limit" do
      stub_materialized_table!

      expect(described_class.new(dataset, limit: "not-a-number").call[:limit])
        .to eq(described_class::DEFAULT_LIMIT)
    end

    it "raises a safe error when the dataset was never materialized" do
      expect { described_class.new(dataset).call }
        .to raise_error(described_class::PreviewError, /not been materialized yet/)
    end

    it "raises a safe error for a dataset without a schema snapshot" do
      empty = create(:dataset, organization: organization)

      expect { described_class.new(empty).call }
        .to raise_error(described_class::PreviewError, /no schema to preview/)
    end

    it "refuses a view dataset (live queries arrive with the query engine)" do
      view_dataset = create(:dataset, :with_items_schema, organization: organization,
                                                          materialization_strategy: "view")

      expect { described_class.new(view_dataset).call }
        .to raise_error(described_class::PreviewError, /queried live/)
    end
  end
end
