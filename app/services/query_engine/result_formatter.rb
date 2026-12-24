module QueryEngine
  # Q-04 — result normalization (plan §11.1 "Result Formatter"): turns the
  # executor's raw PG::Result into the typed, columnar JSON shape the cache
  # (Q-05), the API (Q-06) and the chart layer (R-03) consume:
  #
  #   { columns: [{ name:, type: }], rows: [[...]], row_count: }
  #
  # Types come from the PostgreSQL column OIDs, never from client input, and
  # values are normalized to JSON-safe primitives: integers stay integers,
  # floats/numerics become numbers (charts consume numbers; the type label
  # preserves the distinction), timestamps/dates become ISO 8601 strings,
  # booleans stay booleans. No credentials or secrets can appear here — the
  # result is query output only.
  class ResultFormatter
    # The OID subset the analytics tables can carry (Ingestion::SchemaManager
    # TYPE_MAP sources); anything unmapped degrades to "string".
    OID_TYPES = {
      16 => "boolean",   # bool
      17 => "binary",    # bytea
      20 => "integer",   # int8
      21 => "integer",   # int2
      23 => "integer",   # int4
      700 => "number",   # float4
      701 => "number",   # float8
      1082 => "date",    # date
      1083 => "time",    # time
      1114 => "datetime", # timestamp
      1184 => "datetime", # timestamptz
      1700 => "number"   # numeric
    }.freeze

    class << self
      def format(pg_result)
        columns = pg_result.fields.each_with_index.map do |name, index|
          { name: name, type: OID_TYPES.fetch(pg_result.ftype(index), "string") }
        end
        types = columns.map { |column| column[:type] }
        rows = pg_result.each_row.map { |row| row.each_with_index.map { |value, index| normalize(types[index], value) } }

        { columns: columns, rows: rows, row_count: rows.size }
      end

      private

      def normalize(type, value)
        case value
        when nil then nil
        when Time, DateTime then value.iso8601
        when Date then value.to_s
        when BigDecimal then value.to_f
        when true, false, Integer, Float then value
        when String then type == "number" ? to_number(value) : value
        else value.to_s
        end
      end

      # A numeric the type map left as text (the pg gem's default numeric
      # decoder) still becomes a number for the chart layer.
      def to_number(value)
        Float(value)
      rescue ArgumentError, TypeError
        value
      end
    end
  end
end
