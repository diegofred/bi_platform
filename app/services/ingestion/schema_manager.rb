module Ingestion
  # I-03 — Naming and creation conventions for the three logical storage
  # layers of plan §5.1 (raw / staging / analytics), implemented as separate
  # schemas of the same PostgreSQL instance that holds the metadata
  # (recorded decision default, plan §25.2 #1: same instance for the MVP,
  # separate instance in production later — confirm before H-06).
  #
  # Every DDL statement is built from internal ids and validated identifiers
  # only; no caller-supplied string reaches SQL unvalidated. Raw tables carry
  # the provenance columns required by plan §5.2 (source, batch, extracted-at,
  # all NOT NULL); staging tables are typed from the connector's discovered
  # column metadata, so a type-invalid row can never be written silently
  # (I-03 AC 1 and AC 2). This class owns DDL only — row loading and
  # publication live in Ingestion::BatchPublisher.
  class SchemaManager
    RAW_SCHEMA = "raw"
    STAGING_SCHEMA = "staging"
    ANALYTICS_SCHEMA = "analytics"
    SCHEMAS = [ RAW_SCHEMA, STAGING_SCHEMA, ANALYTICS_SCHEMA ].freeze

    # Same identifier shape the connectors enforce for source objects (D-03):
    # unquoted PostgreSQL identifiers, additionally validated before use.
    IDENTIFIER_RE = /\A[A-Za-z_][A-Za-z0-9_$]*\z/

    # Source types are information_schema data_type strings (D-03/D-04
    # discovery output). Unknown types degrade to text rather than failing
    # discovery-driven ingestion; typed columns stay typed either way.
    TYPE_MAP = {
      "smallint" => "smallint",
      "integer" => "integer",
      "bigint" => "bigint",
      "decimal" => "numeric",
      "numeric" => "numeric",
      "real" => "real",
      "double precision" => "double precision",
      "text" => "text",
      "character varying" => "text",
      "character" => "text",
      "boolean" => "boolean",
      "date" => "date",
      "timestamp without time zone" => "timestamp",
      "timestamp with time zone" => "timestamptz",
      "time without time zone" => "time",
      "time with time zone" => "timetz",
      "uuid" => "uuid",
      "json" => "jsonb",
      "jsonb" => "jsonb"
    }.freeze

    class << self
      def ensure_schemas!
        SCHEMAS.each do |schema|
          connection.execute("CREATE SCHEMA IF NOT EXISTS #{connection.quote_schema_name(schema)}")
        end
      end

      # Raw tables are keyed by source + batch (plan §5.1 layer 1).
      def raw_table_name(batch)
        "#{RAW_SCHEMA}.s#{batch.data_source_id}_b#{batch.id}"
      end

      # One staging table per batch; the batch id makes it unique and
      # traceable to its IngestionBatch record.
      def staging_table_name(batch)
        "#{STAGING_SCHEMA}.b#{batch.id}"
      end

      # One analytics table per data table; publication swaps its content
      # atomically (BatchPublisher), so the name is stable across syncs.
      def analytics_table_name(data_table)
        "#{ANALYTICS_SCHEMA}.dt#{data_table.id}"
      end

      def create_raw_table(batch)
        ensure_schemas!
        name = raw_table_name(batch)
        connection.execute(<<~SQL)
          CREATE TABLE #{connection.quote_table_name(name)} (
            data_source_id bigint NOT NULL,
            ingestion_batch_id bigint NOT NULL,
            extracted_at timestamptz NOT NULL,
            payload jsonb NOT NULL
          )
        SQL
        name
      end

      # Typed staging table shaped by the discovered column metadata. A
      # non-nullable source column stays NOT NULL: a NULL or wrongly typed
      # value makes the INSERT fail, which BatchPublisher counts as rejected
      # instead of writing it (I-03 AC 2).
      def create_staging_table(batch)
        ensure_schemas!
        columns = batch.data_table.columns_metadata
        raise ArgumentError, "data table has no column metadata" if columns.empty?

        definitions = columns.map do |column|
          "#{connection.quote_column_name(validate_identifier!(column["name"]))} #{pg_type(column["type"])}" \
            "#{column["nullable"] == false ? " NOT NULL" : ""}"
        end
        name = staging_table_name(batch)
        connection.execute("CREATE TABLE #{connection.quote_table_name(name)} (#{definitions.join(", ")})")
        name
      end

      # H-05 — Index strategy for the dynamic analytics tables (a migration
      # cannot index them: they are created at publish time). Each spec names
      # validated columns and a deterministic index name; creation is
      # idempotent (IF NOT EXISTS semantics), so a re-publish finds the
      # existing index instead of accumulating duplicates.
      def ensure_analytics_indexes!(qualified_name, specs)
        validate_qualified_name!(qualified_name)
        specs.each do |spec|
          columns = Array(spec.fetch(:columns)).map { |column| validate_identifier!(column) }
          next if columns.empty?

          connection.add_index(
            qualified_name, columns,
            name: validate_identifier!(spec.fetch(:name)),
            unique: spec[:unique] == true, if_not_exists: true
          )
        end
      end

      def table_exists?(qualified_name)
        validate_qualified_name!(qualified_name)
        connection.select_value(
          "SELECT to_regclass(#{connection.quote(qualified_name)})"
        ).present?
      end

      def drop_table(qualified_name)
        validate_qualified_name!(qualified_name)
        connection.execute("DROP TABLE IF EXISTS #{connection.quote_table_name(qualified_name)}")
      end

      def pg_type(source_type)
        TYPE_MAP.fetch(source_type.to_s.downcase.strip, "text")
      end

      def validate_qualified_name!(qualified_name)
        schema, table = qualified_name.to_s.split(".", 2)
        return qualified_name if SCHEMAS.include?(schema) && table&.match?(IDENTIFIER_RE)

        raise ArgumentError, "invalid storage table name: #{qualified_name.inspect}"
      end

      def validate_identifier!(name)
        unless name.is_a?(String) && name.match?(IDENTIFIER_RE)
          raise ArgumentError, "invalid identifier: #{name.inspect}"
        end

        name
      end

      # Validates a qualified storage name and returns it adapter-quoted, so
      # every statement that interpolates a storage table name goes through
      # this (defense in depth on top of the validation).
      def quoted_table_name(qualified_name)
        validate_qualified_name!(qualified_name)
        connection.quote_table_name(qualified_name)
      end

      private

      def connection
        ActiveRecord::Base.connection
      end
    end
  end
end
