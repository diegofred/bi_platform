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
    def publish!
      validate_publishable!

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
      end

      SchemaManager.drop_table(staging)
      target
    end

    # Drops the batch's staging table without publishing (a failed batch
    # must not leave its temporary storage behind forever).
    def discard_staging!
      SchemaManager.drop_table(SchemaManager.staging_table_name(batch))
    end

    private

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
