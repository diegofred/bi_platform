require "rails_helper"

RSpec.describe Connectors::Csv do
  subject(:connector) { described_class.new(configuration) }

  let(:csv_content) do
    <<~CSV
      id,name,amount,updated_at,active
      1,item 1,10.5,2026-01-01 00:00:00,true
      2,item 2,20,2026-01-01 00:01:00,false
      3,item 3,30,2026-01-01 00:02:00,true
      4,item 4,40,2026-01-01 00:03:00,false
      5,item 5,50,2026-01-01 00:04:00,true
    CSV
  end

  let(:token) { CsvUploadStore.store(StringIO.new(csv_content)) }
  let(:configuration) do
    { "file_token" => token, "table_name" => "connector_items",
      "original_filename" => "connector_items.csv" }
  end

  before { CsvUploadStore.clear! }

  after do
    CsvUploadStore.clear!
    connector.close
  end

  it_behaves_like "a connector implementing the contract"

  it "reports the CSV capabilities (I-06 contract)" do
    expect(connector.capabilities)
      .to eq(incremental_sync: false, schema_discovery: true, pagination: false, read_only: true)
  end

  describe ".derive_table_name" do
    it "derives a valid identifier from the original file name" do
      expect(described_class.derive_table_name("Sales Report 2026.csv")).to eq("sales_report_2026")
    end

    it "falls back to a safe name for unusable file names" do
      expect(described_class.derive_table_name("2026.csv")).to eq("uploaded_csv")
      expect(described_class.derive_table_name(".csv")).to eq("uploaded_csv")
    end
  end

  describe "#test_connection" do
    it "succeeds when the uploaded file is available" do
      expect(connector.test_connection).to be(true)
    end

    it "fails with a safe error when the file is gone (already consumed or cleared)" do
      CsvUploadStore.delete(token)

      expect { connector.test_connection }
        .to raise_error(described_class::ConnectionError, /uploaded CSV file is not available/)
    end

    it "fails safely for a tampered token without touching the filesystem outside the store" do
      tampered = described_class.new("file_token" => "../../etc/passwd")

      expect { tampered.test_connection }
        .to raise_error(described_class::ConnectionError, /uploaded CSV file is not available/)
    end
  end

  describe "#list_tables" do
    it "lists the single uploaded table" do
      expect(connector.list_tables).to eq([ "connector_items" ])
    end
  end

  describe "#describe_table" do
    it "returns the inferred column names and types (I-06 AC 1)" do
      description = connector.describe_table("connector_items")

      expect(description[:name]).to eq("connector_items")
      expect(description[:columns]).to contain_exactly(
        { name: "id", type: "integer", nullable: true },
        { name: "name", type: "text", nullable: true },
        { name: "amount", type: "numeric", nullable: true },
        { name: "updated_at", type: "timestamp without time zone", nullable: true },
        { name: "active", type: "boolean", nullable: true }
      )
    end

    it "respects the header row and normalizes names to storage identifiers" do
      token = CsvUploadStore.store(StringIO.new("First Name,2nd col,DATE\nAda,1,2026-01-01\n"))
      named = described_class.new("file_token" => token, "table_name" => "people")

      columns = named.describe_table("people")[:columns]

      expect(columns.map { |column| column[:name] }).to eq(%w[first_name column_2nd_col date])
      expect(columns.map { |column| column[:type] }).to eq(%w[text integer date])
    ensure
      CsvUploadStore.clear!
    end

    it "returns empty columns for an unknown table instead of failing" do
      expect(connector.describe_table("no_such_table")[:columns]).to be_empty
    end
  end

  describe "#discover_schema" do
    it "returns the uploaded table with its columns" do
      schema = connector.discover_schema

      expect(schema.map { |table| table[:name] }).to eq([ "connector_items" ])
      expect(schema.flat_map { |table| table[:columns] }).to all(include(:name, :type))
    end
  end

  describe "#extract" do
    def extracted_rows(**options)
      rows = []
      connector.extract(table: "connector_items", **options) { |batch| rows.concat(batch) }
      rows
    end

    it "extracts all data rows as hashes keyed by the header (header row excluded)" do
      rows = extracted_rows

      expect(rows.size).to eq(5)
      expect(rows.first).to include("id" => "1", "name" => "item 1", "amount" => "10.5", "active" => "true")
    end

    it "turns empty cells into nil values" do
      token = CsvUploadStore.store(StringIO.new("a,b\n1,\n2,x\n"))
      sparse = described_class.new("file_token" => token, "table_name" => "sparse")

      rows = []
      sparse.extract(table: "sparse") { |batch| rows.concat(batch) }

      expect(rows.first).to eq("a" => "1", "b" => nil)
    ensure
      CsvUploadStore.clear!
    end

    it "respects the total row limit" do
      rows = extracted_rows(limit: 2)

      expect(rows.size).to eq(2)
      expect(rows.last["id"]).to eq("2")
    end

    it "streams in bounded batches (block and enumerator forms)" do
      batch_sizes = []
      connector.extract(table: "connector_items", batch_size: 2) { |batch| batch_sizes << batch.size }

      expect(batch_sizes).to eq([ 2, 2, 1 ])

      enum_batches = connector.extract(table: "connector_items", batch_size: 2).to_a
      expect(enum_batches.flatten.size).to eq(5)
    end

    it "rejects a cursor (CSV has no incremental semantics)" do
      expect { extracted_rows(cursor: { column: "id", value: 1 }) }
        .to raise_error(ArgumentError, /cursor/)
    end

    it "rejects an unknown table name" do
      expect { connector.extract(table: "no_such_table") { |batch| batch } }
        .to raise_error(described_class::QueryError, /unknown table/)
    end

    it "fails with a safe error for a malformed CSV file" do
      token = CsvUploadStore.store(StringIO.new("a,b\n\"unterminated\n"))
      broken = described_class.new("file_token" => token, "table_name" => "broken")

      expect { broken.extract(table: "broken") { |batch| batch } }
        .to raise_error(described_class::QueryError, /malformed CSV/i)
    ensure
      CsvUploadStore.clear!
    end

    it "enforces the hard row cap (defense in depth on top of the upload limit)" do
      stub_const("Connectors::Csv::MAX_ROWS", 3)

      expect { extracted_rows }
        .to raise_error(described_class::QueryError, /row cap exceeded/)
    end
  end

  describe "read-only posture (plan §8.4)" do
    it "never evaluates cell content: formula-looking cells stay plain text" do
      token = CsvUploadStore.store(StringIO.new("formula\n=1+1; DROP TABLE x\n"))
      formulas = described_class.new("file_token" => token, "table_name" => "formulas")

      rows = []
      formulas.extract(table: "formulas") { |batch| rows.concat(batch) }

      expect(rows.first["formula"]).to eq("=1+1; DROP TABLE x")
    ensure
      CsvUploadStore.clear!
    end
  end
end
