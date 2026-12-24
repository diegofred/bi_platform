module Connectors
  # D-04 — MySQL connector (plan §8.3.2), implementing the six-operation
  # contract of §8.1/§8.2 against an external MySQL source. Mirrors the D-03
  # PostgreSQL connector so the contract generalizes across DB adapters.
  #
  # Security posture (plan §8.4): the session is forced read-only
  # (SET SESSION TRANSACTION READ ONLY), a statement timeout
  # (max_execution_time) cancels long SELECTs and a client read timeout
  # bounds every response, identifiers are validated and backtick-quoted,
  # cursor values are escaped through the driver, and connection failures
  # raise a sanitized error that never carries the connection string or
  # credentials. TLS is used whenever the server offers it
  # (ssl_mode "preferred"); verification is never disabled.
  class Mysql < Base
    ConnectionError = Class.new(StandardError)
    QueryError = Class.new(StandardError)

    DEFAULT_BATCH_SIZE = 500
    DEFAULT_STATEMENT_TIMEOUT_MS = 5_000
    DEFAULT_CONNECT_TIMEOUT_S = 5
    CONNECTION_ERROR_MESSAGE =
      "could not connect to the MySQL server (check host, port, database and credentials)"
    # Identifiers (table/column/database names) are restricted to unquoted
    # MySQL identifiers and additionally quoted with backticks, so no
    # caller-supplied name can change the shape of a query.
    IDENTIFIER_RE = /\A[A-Za-z_][A-Za-z0-9_$]*\z/

    def initialize(configuration = {}, credentials = {})
      @settings = normalize_settings(configuration, credentials)
    end

    def test_connection
      connection.query("SELECT 1")
      true
    rescue Mysql2::Error
      raise ConnectionError, CONNECTION_ERROR_MESSAGE
    ensure
      close
    end

    def discover_schema
      list_tables.map { |table| describe_table(table) }
    end

    def list_tables
      run_query(<<~SQL).map { |row| row["table_name"] }
        SELECT table_name AS table_name FROM information_schema.tables
        WHERE table_schema = #{quote_str(schema)} AND table_type = 'BASE TABLE'
        ORDER BY table_name
      SQL
    end

    def describe_table(table_name)
      ident = validate_identifier!(table_name)
      rows = run_query(<<~SQL)
        SELECT column_name AS column_name, data_type AS data_type, is_nullable AS is_nullable
        FROM information_schema.columns
        WHERE table_schema = #{quote_str(schema)} AND table_name = #{quote_str(ident)}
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
    rescue Mysql2::Error
      nil
    ensure
      @connection = nil
    end

    private

    attr_reader :settings

    def connection
      @connection ||= begin
        conn = Mysql2::Client.new(
          host: settings[:host],
          port: settings[:port],
          username: settings[:user],
          password: settings[:password],
          database: settings[:database],
          connect_timeout: settings[:connect_timeout_s],
          read_timeout: settings[:read_timeout_s],
          ssl_mode: "preferred",
          database_timezone: :utc
        )
        conn.query("SET SESSION max_execution_time = #{settings[:statement_timeout_ms]}")
        conn.query("SET SESSION TRANSACTION READ ONLY")
        conn
      rescue Mysql2::Error
        @connection = nil
        raise ConnectionError, CONNECTION_ERROR_MESSAGE
      end
    end

    def run_query(sql)
      connection.query(sql).to_a
    rescue Mysql2::Error => e
      raise QueryError, e.message
    end

    def validate_identifier!(name)
      raise ArgumentError, "invalid identifier: #{name.inspect}" unless name.is_a?(String) && name.match?(IDENTIFIER_RE)

      name
    end

    def schema
      @schema ||= validate_identifier!(settings[:database])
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
          "SELECT * FROM #{quote_ident(table)} WHERE #{quote_ident(cursor_column)} > #{quote_value(cursor_value)} " \
          "ORDER BY #{quote_ident(cursor_column)} LIMIT #{size}"
        )
      else
        order = primary_key_column(table)
        order_clause = order ? "ORDER BY #{quote_ident(order)}" : ""
        run_query(
          "SELECT * FROM #{quote_ident(table)} #{order_clause} LIMIT #{size} OFFSET #{offset}"
        )
      end
    end

    def primary_key_column(table)
      run_query(<<~SQL).map { |row| row["column_name"] }.first
        SELECT kcu.column_name AS column_name
        FROM information_schema.table_constraints tc
        JOIN information_schema.key_column_usage kcu
          ON tc.constraint_name = kcu.constraint_name AND tc.table_schema = kcu.table_schema
        WHERE tc.table_schema = #{quote_str(schema)} AND tc.table_name = #{quote_str(table)}
          AND tc.constraint_type = 'PRIMARY KEY'
        ORDER BY kcu.ordinal_position
      SQL
    end

    def quote_ident(name)
      "`#{validate_identifier!(name)}`"
    end

    # Values never come from identifiers; they are escaped through the
    # driver's escape function so a caller-supplied cursor value cannot
    # change the shape of a query (plan §8.4 / §11.4 posture).
    def quote_value(value)
      case value
      when nil then "NULL"
      when Integer, Float then value.to_s
      when true then "TRUE"
      when false then "FALSE"
      when Time then quote_str(value.strftime("%Y-%m-%d %H:%M:%S"))
      else quote_str(value.to_s)
      end
    end

    def quote_str(value)
      "'#{connection.escape(value)}'"
    end

    def normalize_settings(configuration, credentials)
      merged = stringify_keys(configuration).merge(stringify_keys(credentials))
      statement_timeout_ms = Integer(merged["statement_timeout_ms"] || DEFAULT_STATEMENT_TIMEOUT_MS)
      {
        host: merged["host"] || "localhost",
        port: Integer(merged["port"] || 3306),
        database: merged["database"] || merged["dbname"] || merged["schema"],
        user: merged["user"] || merged["username"],
        password: merged["password"],
        statement_timeout_ms: statement_timeout_ms,
        connect_timeout_s: Integer(merged["connect_timeout_s"] || DEFAULT_CONNECT_TIMEOUT_S),
        # Client-side bound for any response (max_execution_time covers
        # SELECTs only; a slow non-SELECT or a stalled server still ends).
        read_timeout_s: (statement_timeout_ms / 1000.0).ceil + 5
      }
    end

    def stringify_keys(hash)
      hash.transform_keys(&:to_s)
    end
  end
end
