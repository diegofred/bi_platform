require "rails_helper"

RSpec.describe Connectors::Xlsx do
  subject(:connector) { described_class.new(configuration) }

  # Multi-sheet, typed fixture (I-07 AC): numbers, dates, booleans and a
  # formula cell with a cached value.
  let(:sheets) do
    {
      "Data" => [
        %w[id name updated_at total active],
        [ 1, "item 1", Date.new(2026, 1, 1), [ :formula, "B2&\" x\"", 10.5 ], true ],
        [ 2, "item 2", Date.new(2026, 1, 2), [ :formula, "B3&\" x\"", 20 ], false ],
        [ 3, "item 3", Date.new(2026, 1, 3), 30.75, true ]
      ],
      "Lookup" => [
        %w[code label],
        %w[ACTIVE Active]
      ]
    }
  end

  let(:token) { XlsxFixture.store(sheets) }
  let(:configuration) do
    { "file_token" => token, "table_name" => "connector_items",
      "original_filename" => "connector_items.xlsx" }
  end

  before { CsvUploadStore.clear! }

  after do
    CsvUploadStore.clear!
    connector.close
  end

  it_behaves_like "a connector implementing the contract"

  it "reports the XLSX capabilities (I-07 contract)" do
    expect(connector.capabilities)
      .to eq(incremental_sync: false, schema_discovery: true, pagination: false, read_only: true)
  end

  describe ".derive_table_name" do
    it "derives a valid identifier from the original file name" do
      expect(described_class.derive_table_name("Sales Report 2026.xlsx")).to eq("sales_report_2026")
    end

    it "falls back to a safe name for unusable file names" do
      expect(described_class.derive_table_name("2026.xlsx")).to eq("uploaded_xlsx")
      expect(described_class.derive_table_name(".xlsx")).to eq("uploaded_xlsx")
    end
  end

  describe "#test_connection" do
    it "succeeds when the uploaded workbook is available and readable" do
      expect(connector.test_connection).to be(true)
    end

    it "fails with a safe error when the file is gone (already consumed or cleared)" do
      CsvUploadStore.delete(token)

      expect { connector.test_connection }
        .to raise_error(described_class::ConnectionError, /uploaded XLSX file is not available/)
    end

    it "fails safely for a tampered token without touching the filesystem outside the store" do
      tampered = described_class.new("file_token" => "../../etc/passwd")

      expect { tampered.test_connection }
        .to raise_error(described_class::ConnectionError, /uploaded XLSX file is not available/)
    end

    it "fails safely when the file is not a readable workbook" do
      broken_token = CsvUploadStore.store(StringIO.new("this is not a zip archive"))
      broken = described_class.new("file_token" => broken_token, "table_name" => "broken")

      expect { broken.test_connection }
        .to raise_error(described_class::ConnectionError, /uploaded XLSX file is not available/)
    end
  end

  describe "#list_tables" do
    it "lists the single uploaded table" do
      expect(connector.list_tables).to eq([ "connector_items" ])
    end
  end

  describe "#describe_table" do
    it "returns the inferred column names and types from the workbook cells (I-06 AC 1 via XLSX)" do
      description = connector.describe_table("connector_items")

      expect(description[:name]).to eq("connector_items")
      expect(description[:columns]).to contain_exactly(
        { name: "id", type: "integer", nullable: true },
        { name: "name", type: "text", nullable: true },
        { name: "updated_at", type: "date", nullable: true },
        { name: "total", type: "numeric", nullable: true },
        { name: "active", type: "boolean", nullable: true }
      )
    end

    it "respects the header row and normalizes names to storage identifiers" do
      token = XlsxFixture.store("Data" => [ %w[First Name], [ "Ada" ] ])
      named = described_class.new("file_token" => token, "table_name" => "people")

      columns = named.describe_table("people")[:columns]

      expect(columns.map { |column| column[:name] }).to eq(%w[first name])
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

    it "extracts all data rows with their workbook types (header row excluded)" do
      rows = extracted_rows

      expect(rows.size).to eq(3)
      expect(rows.first).to eq(
        "id" => 1, "name" => "item 1", "updated_at" => Date.new(2026, 1, 1),
        "total" => 10.5, "active" => true
      )
      expect(rows.third["total"]).to eq(30.75)
      expect(rows.second["active"]).to be(false)
    end

    it "reads formula cells as their cached values, never evaluating anything (I-07 AC)" do
      rows = extracted_rows

      expect(rows.first["total"]).to eq(10.5)
      expect(rows.second["total"]).to eq(20)
    end

    it "respects the total row limit" do
      rows = extracted_rows(limit: 2)

      expect(rows.size).to eq(2)
      expect(rows.last["id"]).to eq(2)
    end

    it "streams in bounded batches (block and enumerator forms)" do
      batch_sizes = []
      connector.extract(table: "connector_items", batch_size: 2) { |batch| batch_sizes << batch.size }

      expect(batch_sizes).to eq([ 2, 1 ])

      enum_batches = connector.extract(table: "connector_items", batch_size: 2).to_a
      expect(enum_batches.flatten.size).to eq(3)
    end

    it "rejects a cursor (a workbook snapshot has no incremental semantics)" do
      expect { extracted_rows(cursor: { column: "id", value: 1 }) }
        .to raise_error(ArgumentError, /cursor/)
    end

    it "rejects an unknown table name" do
      expect { connector.extract(table: "no_such_table") { |batch| batch } }
        .to raise_error(described_class::QueryError, /unknown table/)
    end

    it "enforces the hard row cap (defense in depth on top of the upload limit)" do
      stub_const("Connectors::Xlsx::MAX_ROWS", 2)

      expect { extracted_rows }
        .to raise_error(described_class::QueryError, /row cap exceeded/)
    end
  end

  describe "sheet selection (I-07 contract)" do
    it "uses the first sheet when no sheet is configured" do
      expect(connector.list_tables).to eq([ "connector_items" ])
      rows = []
      connector.extract(table: "connector_items") { |batch| rows.concat(batch) }
      expect(rows.first["name"]).to eq("item 1")
    end

    it "extracts the configured sheet when sheet_name is set" do
      selected = described_class.new(configuration.merge("sheet_name" => "Lookup"))

      rows = []
      selected.extract(table: "connector_items") { |batch| rows.concat(batch) }

      expect(rows).to eq([ { "code" => "ACTIVE", "label" => "Active" } ])
    end

    it "fails with a safe, actionable error for an unknown sheet name" do
      missing = described_class.new(configuration.merge("sheet_name" => "Nope"))

      expect { missing.extract(table: "connector_items") { |batch| batch } }
        .to raise_error(described_class::QueryError, /sheet "Nope" does not exist/)
    end
  end

  describe "read-only posture (plan §8.4)" do
    it "never executes workbook content: formula cells yield their cached values only" do
      # The fixture's formula cells carry expressions; the connector only
      # ever reads the cached values (roo has no evaluation path and no VBA
      # execution), so the hostile-looking expressions never run.
      rows = []
      connector.extract(table: "connector_items") { |batch| rows.concat(batch) }

      expect(rows.first["total"]).to eq(10.5)
      expect(rows.second["total"]).to eq(20)
    end
  end
end
