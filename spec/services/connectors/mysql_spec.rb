require "rails_helper"
require "stringio"

RSpec.describe Connectors::Mysql do
  subject(:connector) do
    described_class.new(
      MysqlConnectorTestDatabase.reader_configuration,
      MysqlConnectorTestDatabase.reader_credentials
    )
  end

  before { MysqlConnectorTestDatabase.reset }


  after { connector.close }

  it_behaves_like "a connector implementing the contract"

  it "reports the MySQL capabilities (D-04 contract, same shape as D-03)" do
    expect(connector.capabilities)
      .to eq(incremental_sync: true, schema_discovery: true, pagination: false, read_only: true)
  end

  describe "#test_connection" do
    it "succeeds with valid credentials against the local MySQL" do
      expect(connector.test_connection).to be(true)
    end

    it "fails with a safe error for invalid credentials (no secret in the message)" do
      broken = described_class.new(
        MysqlConnectorTestDatabase.reader_configuration,
        "username" => MysqlConnectorTestDatabase::USER,
        "password" => "definitely-wrong-secret-pw"
      )

      expect { broken.test_connection }
        .to raise_error(described_class::ConnectionError) do |error|
          expect(error.message).not_to include("definitely-wrong-secret-pw")
        end
    end

    it "fails for an unreachable host and never includes a connection string" do
      unreachable = described_class.new(
        { "host" => "127.0.0.1", "port" => 59_999, "database" => MysqlConnectorTestDatabase::DATABASE },
        MysqlConnectorTestDatabase.reader_credentials
      )

      expect { unreachable.test_connection }
        .to raise_error(described_class::ConnectionError) { |e| expect(e.message).not_to include("mysql2://") }
    end

    it "never leaks credentials into the logs on connection failure" do
      io = StringIO.new
      original_logger = Rails.logger
      Rails.logger = Logger.new(io)
      broken = described_class.new(
        MysqlConnectorTestDatabase.reader_configuration,
        "username" => MysqlConnectorTestDatabase::USER,
        "password" => "logged-secret-pw"
      )

      expect { broken.test_connection }.to raise_error(described_class::ConnectionError)
      expect(io.string).not_to include("logged-secret-pw")
    ensure
      Rails.logger = original_logger
    end
  end

  describe "#list_tables" do
    it "lists the base tables of the source database and no system tables" do
      expect(connector.list_tables).to contain_exactly("connector_items", "connector_lookup")
    end
  end

  describe "#describe_table" do
    it "returns column names and types (D-04 AC 3)" do
      description = connector.describe_table("connector_items")

      expect(description[:name]).to eq("connector_items")
      expect(description[:columns]).to contain_exactly(
        { name: "id", type: "int", nullable: false },
        { name: "name", type: "varchar", nullable: false },
        { name: "amount", type: "int", nullable: false },
        { name: "updated_at", type: "timestamp", nullable: false }
      )
    end

    it "returns empty columns for an unknown table instead of failing" do
      expect(connector.describe_table("no_such_table")[:columns]).to be_empty
    end

    it "rejects identifiers that are not plain MySQL identifiers" do
      expect { connector.describe_table("connector_items; DROP TABLE connector_items") }
        .to raise_error(ArgumentError)
    end
  end

  describe "#discover_schema" do
    it "returns every table with its columns" do
      schema = connector.discover_schema

      expect(schema.map { |table| table[:name] }).to contain_exactly("connector_items", "connector_lookup")
      expect(schema.flat_map { |table| table[:columns] }).to all(include(:name, :type))
    end
  end

  describe "#extract" do
    # The enumerator yields batches (memory-bounded contract); flatten for
    # row-level assertions.
    def extracted_rows(**options)
      rows = []
      connector.extract(table: "connector_items", **options) { |batch| rows.concat(batch) }
      rows
    end

    it "extracts all rows as typed hashes (full refresh)" do
      rows = extracted_rows

      expect(rows.size).to eq(MysqlConnectorTestDatabase::ITEM_COUNT)
      expect(rows.first).to include("id" => 1, "name" => "item 1", "amount" => 10)
      expect(rows.first["updated_at"].to_s).to start_with("2026-01-01 00:00:00")
    end

    it "respects the total row limit (D-04 AC 3)" do
      rows = extracted_rows(limit: 7)

      expect(rows.size).to eq(7)
      expect(rows.last["id"]).to eq(7)
    end

    it "streams in bounded batches (block and enumerator forms)" do
      batch_sizes = []
      connector.extract(table: "connector_items", batch_size: 10) { |batch| batch_sizes << batch.size }

      expect(batch_sizes).to eq([ 10, 10, 5 ])
    end

    it "extracts only rows after the cursor value (incremental, keyset pagination)" do
      rows = extracted_rows(cursor: { column: "id", value: 20 })

      expect(rows.map { |row| row["id"] }).to eq([ 21, 22, 23, 24, 25 ])
    end

    it "supports a timestamp cursor column and a limit together" do
      rows = extracted_rows(cursor: { column: "updated_at", value: "2026-01-01 00:05:00" }, limit: 2)

      # item 6 carries updated_at 00:05:00; the keyset comparison is strict (>).
      expect(rows.map { |row| row["id"] }).to eq([ 7, 8 ])
    end

    it "rejects an invalid cursor column name" do
      expect { extracted_rows(cursor: { column: "id; DROP TABLE x", value: 1 }) }
        .to raise_error(ArgumentError)
    end

    it "rejects a table name that is not a plain identifier" do
      expect { connector.extract(table: "connector_items WHERE 1=1") { |batch| batch } }
        .to raise_error(ArgumentError)
    end

    it "treats a hostile cursor value as data, never as SQL (escaped, not executed)" do
      # MySQL coerces a quoted string to its numeric prefix; executing the
      # payload as SQL would return every row (OR 1=1), so matching the
      # plain cursor-20 result proves the value stayed a literal.
      hostile = extracted_rows(cursor: { column: "id", value: "20 OR 1=1" })
      plain = extracted_rows(cursor: { column: "id", value: 20 })

      expect(hostile.map { |row| row["id"] }).to eq(plain.map { |row| row["id"] })
    end
  end

  describe "read-only session (D-04 AC 4)" do
    it "runs the session with transaction_read_only on" do
      expect(connector.send(:run_query, "SELECT @@session.transaction_read_only AS ro").first["ro"].to_s)
        .to eq("1")
    end

    it "fails an attempted write through the connector" do
      # The SELECT-only grants deny the write before the session flag is
      # consulted; either layer refusing satisfies the read-only contract.
      expect { connector.send(:run_query, "INSERT INTO connector_lookup (code, label) VALUES ('X', 'x')") }
        .to raise_error(described_class::QueryError, /(command denied|read only)/i)
    end

    it "fails an attempted write even with the session flag bypassed (SELECT-only grants)" do
      connector.send(:connection).query("SET SESSION TRANSACTION READ WRITE")

      expect { connector.send(:run_query, "INSERT INTO connector_lookup (code, label) VALUES ('X', 'x')") }
        .to raise_error(described_class::QueryError, /(command denied|read only)/i)
    end
  end

  describe "statement timeout (D-04 AC 5)" do
    it "cancels a long-running query" do
      fast = described_class.new(
        MysqlConnectorTestDatabase.reader_configuration.merge("statement_timeout_ms" => 500),
        MysqlConnectorTestDatabase.reader_credentials
      )

      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      # max_execution_time applies to SELECTs but exempts SLEEP(); a
      # cartesian information_schema scan is the deterministic slow query.
      expect { fast.send(:run_query, slow_query) }
        .to raise_error(described_class::QueryError, /maximum statement execution time/i)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start

      expect(elapsed).to be < 5
    ensure
      fast&.close
    end
  end

  private

  def slow_query
    <<~SQL
      SELECT COUNT(*) FROM information_schema.columns a
      JOIN information_schema.columns b ON a.table_name <> b.table_name
      JOIN information_schema.columns c ON b.column_name <> c.column_name
    SQL
  end
end
