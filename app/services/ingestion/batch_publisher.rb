module Ingestion
  # I-03 — Owns the storage lifecycle of one ingestion batch on top of
  # SchemaManager's tables: loading rows into the typed staging table
  # (type-invalid rows are counted as rejected, never written — AC 2) and
  # publishing a validated batch into the analytics layer with an atomic
  # swap (AC 3). Publication refuses a failed or partial batch, so valid
  # analytics content is never replaced by one (AC 4, plan §5.2/§9.2).
  #
  # The publisher never mutates the IngestionBatch record; it returns the
  # counts it observed and the caller (I-04 pipeline) persists them on the
  # batch before asking for publication.
  class BatchPublisher
    PublicationError = Class.new(StandardError)

    attr_reader :batch

    def initialize(batch)
      @batch = batch
    end

    # Inserts rows into the batch's staging table, one savepoint per row: a
    # row that violates the typed columns is rolled back alone and counted
    # as rejected (AC 2). Values are bound as parameters; identifiers are
    # validated by SchemaManager conventions. Returns { written:, rejected: }.
    def stage_rows(rows)
      staging = SchemaManager.staging_table_name(batch)
      unless SchemaManager.table_exists?(staging)
        raise PublicationError, "staging table #{staging} does not exist"
      end

      written = 0
      rejected = 0
      return { written: written, rejected: rejected } if rows.empty?

      pg = raw_connection
      connection.transaction do
        rows.each do |row|
          pg.exec("SAVEPOINT row_insert")
          begin
            pg.exec_params(insert_sql(staging, row), row.values)
            written += 1
          rescue PG::Error
            pg.exec("ROLLBACK TO SAVEPOINT row_insert")
            rejected += 1
          end
        end
      end
      { written: written, rejected: rejected }
    end

    # Publishes the validated staging batch into the analytics table of the
    # batch's data table. The swap is one transaction that replaces the
    # content in place (DELETE + INSERT under an ACCESS EXCLUSIVE lock), so
    # the relation object never disappears: a concurrent reader sees either
    # the old or the new content — never a partial batch and never a missing
    # table (AC 3; a rename-based swap fails readers that wait through it,
    # because the relation they resolved is dropped at commit). Refuses
    # anything but a running batch whose staging row count and counters are
    # fully accounted for (AC 4); a refused publication leaves the previous
    # analytics table untouched. The staging table is dropped after a
    # successful publish (cleanup contract) and left in place after a
    # failure for inspection.
    #
    # I-05 — an incremental batch merges instead of replacing: the staged
    # window is upserted into the existing analytics table by primary key,
    # so a re-read window (retry after a failure, repeated cursor, updated
    # source rows) updates the rows it already published instead of
    # duplicating them (plan §19.2 case 7). The merge runs under the same
    # ACCESS EXCLUSIVE lock, so a concurrent reader still never sees a
    # partial batch.
    def publish!
      validate_publishable!

      if batch.data_table.incremental?
        merge_publish!
      else
        swap_publish!
      end
    end

    # Drops the batch's staging table without publishing (a failed batch
    # must not leave its temporary storage behind forever).
    def discard_staging!
      SchemaManager.drop_table(SchemaManager.staging_table_name(batch))
    end

    private

    # Full-refresh publication: the previous content is replaced in place.
    def swap_publish!
      staging = SchemaManager.staging_table_name(batch)
      target = SchemaManager.analytics_table_name(batch.data_table)

      connection.transaction do
        if SchemaManager.table_exists?(target)
          connection.execute("LOCK TABLE #{SchemaManager.quoted_table_name(target)} IN ACCESS EXCLUSIVE MODE")
          connection.execute("DELETE FROM #{SchemaManager.quoted_table_name(target)}")
        else
          connection.execute(
            "CREATE TABLE #{SchemaManager.quoted_table_name(target)} (LIKE #{SchemaManager.quoted_table_name(staging)} INCLUDING ALL)"
          )
        end
        connection.execute(
          "INSERT INTO #{SchemaManager.quoted_table_name(target)} SELECT * FROM #{SchemaManager.quoted_table_name(staging)}"
        )
        # H-05 — the published content is indexed in the same transaction
        # (primary-key and cursor columns), so the table is query-ready and
        # incremental-sync-ready the moment the batch commits.
        SchemaManager.ensure_analytics_indexes!(target, analytics_index_specs)
      end

      SchemaManager.drop_table(staging)
      target
    end

    # Incremental publication: the staged window is merged into the existing
    # analytics table with a primary-key upsert. The unique index backing the
    # conflict target is created in the same transaction (idempotently), so a
    # target first published by a full-refresh batch is upgraded in place.
    # A source with duplicate primary-key values makes index creation fail,
    # which fails the batch and leaves the previous content intact.
    def merge_publish!
      staging = SchemaManager.staging_table_name(batch)
      target = SchemaManager.analytics_table_name(batch.data_table)
      keys = primary_key_columns

      connection.transaction do
        if SchemaManager.table_exists?(target)
          connection.execute("LOCK TABLE #{SchemaManager.quoted_table_name(target)} IN ACCESS EXCLUSIVE MODE")
        else
          connection.execute(
            "CREATE TABLE #{SchemaManager.quoted_table_name(target)} (LIKE #{SchemaManager.quoted_table_name(staging)} INCLUDING ALL)"
          )
        end
        ensure_primary_key_index!(target, keys)
        # H-05 — the cursor column is indexed alongside the primary key, so
        # the incremental window shape (keyset reads by cursor) stays
        # indexed on the published table (AC 2).
        SchemaManager.ensure_analytics_indexes!(target, analytics_index_specs)
        connection.execute(merge_sql(target, staging, keys))
      end

      SchemaManager.drop_table(staging)
      target
    end

    def primary_key_columns
      keys = Array(batch.data_table.primary_key_metadata)
                   .map { |name| SchemaManager.validate_identifier!(name) }
      return keys unless keys.empty?

      raise PublicationError,
            "incremental batch #{batch.id} cannot be published: the data table has no primary key metadata"
    end

    def ensure_primary_key_index!(target, keys)
      # ActiveRecord's add_index quotes the identifiers itself, so no SQL is
      # built by string interpolation here; the keys are validated
      # identifiers regardless (SchemaManager conventions).
      connection.add_index(
        target, keys, unique: true, name: primary_key_index_name, if_not_exists: true
      )
    end

    # Deterministic per-table name, so re-publishing finds the existing index
    # instead of accumulating duplicates.
    def primary_key_index_name
      "uq_dt#{batch.data_table_id}_pk"
    end

    # H-05 — the indexes the published analytics table carries beyond the
    # merge path's unique primary-key index (which merge_publish! creates
    # itself): the primary-key columns of full-refresh tables (non-unique —
    # a full refresh never deduplicates) and, for incremental tables, the
    # cursor column incremental sync reads by (AC 2).
    def analytics_index_specs
      specs = []
      keys = Array(batch.data_table.primary_key_metadata)
      if keys.present? && !batch.data_table.incremental?
        specs << { columns: keys, name: "idx_dt#{batch.data_table_id}_pk" }
      end
      cursor = batch.data_table.cursor_column
      if batch.data_table.incremental? && cursor.present?
        specs << { columns: [ cursor ], name: "idx_dt#{batch.data_table_id}_cursor" }
      end
      specs
    end

    def merge_sql(target, staging, keys)
      conflict_columns = keys.map { |key| connection.quote_column_name(key) }.join(", ")
      updates = staging_columns - keys
      action = if updates.empty?
                 "DO NOTHING"
      else
                 "DO UPDATE SET " + updates.map do |column|
                   quoted = connection.quote_column_name(column)
                   "#{quoted} = EXCLUDED.#{quoted}"
                 end.join(", ")
      end

      "INSERT INTO #{SchemaManager.quoted_table_name(target)} " \
        "SELECT * FROM #{SchemaManager.quoted_table_name(staging)} " \
        "ON CONFLICT (#{conflict_columns}) #{action}"
    end

    def staging_columns
      batch.data_table.column_names.map { |name| SchemaManager.validate_identifier!(name) }
    end

    def validate_publishable!
      unless batch.status == "running"
        raise PublicationError, "batch #{batch.id} is #{batch.status}, only a running batch can be published"
      end
      unless SchemaManager.table_exists?(SchemaManager.staging_table_name(batch))
        raise PublicationError, "staging table for batch #{batch.id} does not exist"
      end

      staged = connection.select_value(
        "SELECT count(*) FROM #{SchemaManager.quoted_table_name(SchemaManager.staging_table_name(batch))}"
      ).to_i
      if staged != batch.records_written
        raise PublicationError,
              "staging holds #{staged} rows but the batch recorded #{batch.records_written} written"
      end
      if batch.records_read != batch.records_written + batch.records_rejected
        raise PublicationError,
              "batch counters do not account for every read row " \
              "(#{batch.records_read} read vs #{batch.records_written} written + #{batch.records_rejected} rejected)"
      end
    end

    # INSERT with bound parameters ($1..$n); column names come from the
    # extracted rows and are validated as storage identifiers first.
    def insert_sql(staging, row)
      columns = row.keys.map { |name| SchemaManager.validate_identifier!(name) }
      placeholders = columns.each_index.map { |index| "$#{index + 1}" }.join(", ")
      "INSERT INTO #{staging} (#{columns.join(", ")}) VALUES (#{placeholders})"
    end

    def connection
      ActiveRecord::Base.connection
    end

    # The same underlying PostgreSQL connection ActiveRecord uses, so
    # exec_params participates in the enclosing transaction and savepoints.
    def raw_connection
      connection.raw_connection or raise PublicationError, "no database connection available"
    end
  end
end
