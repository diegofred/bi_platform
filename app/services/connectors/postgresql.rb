module Connectors
  # D-03 — PostgreSQL connector (plan §8.3.1), implementing the six-operation
  # contract of §8.1/§8.2 against an external PostgreSQL source.
  #
  # Security posture (plan §8.4): the session is forced read-only
  # (default_transaction_read_only=on), a statement timeout cancels long
  # queries, identifiers are validated and quoted, cursor values are
  # parameterized, and connection failures raise a sanitized error that never
  # carries the connection string or credentials. TLS is used whenever the
  # server offers it (sslmode "prefer"); verification is never disabled.
  class Postgresql < Base
    ConnectionError = Class.new(StandardError)
    QueryError = Class.new(StandardError)

    DEFAULT_BATCH_SIZE = 500
    DEFAULT_STATEMENT_TIMEOUT_MS = 5_000
    DEFAULT_CONNECT_TIMEOUT_S = 5
    CONNECTION_ERROR_MESSAGE =
      "could not connect to the PostgreSQL server (check host, port, database and credentials)"
    # Identifiers (table/column/schema names) are restricted to unquoted
    # PostgreSQL identifiers and additionally quoted with quote_ident, so no
    # caller-supplied name can change the shape of a query.
    IDENTIFIER_RE = /\A[A-Za-z_][A-Za-z0-9_$]*\z/

    def initialize(configuration = {}, credentials = {})
      @settings = normalize_settings(configuration, credentials)
    end

    def test_connection
      connection.exec("SELECT 1")
      true
    rescue PG::Error
      raise ConnectionError, CONNECTION_ERROR_MESSAGE
    ensure
      close
    end

    def discover_schema
      list_tables.map { |table| describe_table(table) }
    end

    def list_tables
      run_query(<<~SQL, [ schema ]).map { |row| row["table_name"] }
        SELECT table_name FROM information_schema.tables
        WHERE table_schema = $1 AND table_type = 'BASE TABLE'
        ORDER BY table_name
      SQL
    end

    def describe_table(table_name)
      ident = validate_identifier!(table_name)
      rows = run_query(<<~SQL, [ schema, ident ])
        SELECT column_name, data_type, is_nullable FROM information_schema.columns
        WHERE table_schema = $1 AND table_name = $2
        ORDER BY ordinal_position
      SQL
      columns = rows.map do |row|
        { name: row["column_name"], type: row["data_type"], nullable: row["is_nullable"] == "YES" }
      end
      { name: ident, columns: columns }
    end

    # Full extract when `cursor` is nil; keyset-paginated extract when cursor
    # is a Hash { column:, value: } (I-05 consumes this). Yields batches of
    # row hashes so memory stays bounded by one batch; returns an Enumerator
    # when no block is given. `limit` caps the total row count.
    def extract(table:, cursor: nil, limit: nil, batch_size: DEFAULT_BATCH_SIZE)
      ident = validate_identifier!(table)
      return enum_for(:each_batch, ident, cursor, limit, batch_size) unless block_given?

      each_batch(ident, cursor, limit, batch_size) { |batch| yield batch }
    end

    def capabilities
      { incremental_sync: true, schema_discovery: true, pagination: false, read_only: true }
    end

    def close
      @connection&.close
    rescue PG::Error
      nil
    ensure
      @connection = nil
    end

    private

    attr_reader :settings

    def connection
      @connection ||= begin
        conn = PG.connect(
          host: settings[:host],
          port: settings[:port],
          dbname: settings[:dbname],
          user: settings[:user],
          password: settings[:password],
          connect_timeout: settings[:connect_timeout_s],
          sslmode: "prefer",
          options: "-c default_transaction_read_only=on -c statement_timeout=#{settings[:statement_timeout_ms]}"
        )
        conn.type_map_for_results = PG::BasicTypeMapForResults.new(conn)
        conn
      end
    rescue PG::Error
      @connection = nil
      raise ConnectionError, CONNECTION_ERROR_MESSAGE
    end

    def run_query(sql, params = [])
      connection.exec_params(sql, params)
    rescue PG::Error => e
      message = e.result&.error_field(PG::PG_DIAG_MESSAGE_PRIMARY) || "query failed"
      raise QueryError, message
    end

    def validate_identifier!(name)
      raise ArgumentError, "invalid identifier: #{name.inspect}" unless name.is_a?(String) && name.match?(IDENTIFIER_RE)

      name
    end

    def schema
      @schema ||= validate_identifier!(settings[:schema])
    end

    def each_batch(table, cursor, limit, batch_size)
      cursor_column = cursor && validate_identifier!(cursor.fetch(:column))
      fetched = 0
      loop do
        size = limit ? [ limit - fetched, batch_size ].min : batch_size
        break if size <= 0

        rows = fetch_batch(table, cursor_column, cursor&.fetch(:value), size, fetched)
        break if rows.empty?

        yield rows
        fetched += rows.size
        break if rows.size < size

        cursor = cursor && { column: cursor_column, value: rows.last[cursor_column] }
      end
    end

    def fetch_batch(table, cursor_column, cursor_value, size, offset)
      if cursor_column
        run_query(
          "SELECT * FROM #{quote_ident(table)} WHERE #{quote_ident(cursor_column)} > $1 " \
          "ORDER BY #{quote_ident(cursor_column)} LIMIT #{size}",
          [ cursor_value ]
        ).to_a
      else
        order = primary_key_column(table)
        order_clause = order ? "ORDER BY #{quote_ident(order)}" : ""
        run_query(
          "SELECT * FROM #{quote_ident(table)} #{order_clause} LIMIT #{size} OFFSET #{offset}"
        ).to_a
      end
    end

    def primary_key_column(table)
      run_query(<<~SQL, [ schema, table ]).map { |row| row["column_name"] }.first
        SELECT kcu.column_name
        FROM information_schema.table_constraints tc
        JOIN information_schema.key_column_usage kcu
          ON tc.constraint_name = kcu.constraint_name AND tc.table_schema = kcu.table_schema
        WHERE tc.table_schema = $1 AND tc.table_name = $2 AND tc.constraint_type = 'PRIMARY KEY'
        ORDER BY kcu.ordinal_position
      SQL
    end

    def quote_ident(name)
      connection.quote_ident(validate_identifier!(name))
    end

    def normalize_settings(configuration, credentials)
      merged = stringify_keys(configuration).merge(stringify_keys(credentials))
      {
        host: merged["host"] || "localhost",
        port: Integer(merged["port"] || 5432),
        dbname: merged["dbname"] || merged["database"],
        user: merged["user"] || merged["username"],
        password: merged["password"],
        schema: merged["schema"] || "public",
        statement_timeout_ms: Integer(merged["statement_timeout_ms"] || DEFAULT_STATEMENT_TIMEOUT_MS),
        connect_timeout_s: Integer(merged["connect_timeout_s"] || DEFAULT_CONNECT_TIMEOUT_S)
      }
    end

    def stringify_keys(hash)
      hash.transform_keys(&:to_s)
    end
  end
end
