module Ingestion
  # I-04 — The row-moving mechanics of one ingestion batch (plan §9.1 steps
  # 7–9): streams a full-refresh extraction from the source connector into
  # the raw layer (provenance columns of plan §5.2) and the typed staging
  # layer (BatchPublisher#stage_rows, which counts type-invalid rows as
  # rejected), persisting the batch counters after every chunk so a crash
  # never loses the observed progress.
  #
  # The load is re-entrant: a retry after an interrupted run drops this
  # batch's own raw/staging tables (keyed by the batch id, owned by nobody
  # else) and restarts the extraction from scratch, so counters and content
  # always describe exactly one complete pass (I-04 AC 1).
  class Importer
    BATCH_SIZE = 500

    def initialize(batch)
      @batch = batch
    end

    # Returns { records_read:, records_written:, records_rejected: } for the
    # completed pass; the counters are also persisted on the batch.
    def load!
      connector = build_connector
      prepare_tables!
      extracted_at = Time.current
      read = written = rejected = 0

      connector.extract(table: data_table.table_name, batch_size: BATCH_SIZE) do |rows|
        read += rows.size
        insert_raw_rows(rows, extracted_at)
        staged = publisher.stage_rows(rows)
        written += staged.fetch(:written)
        rejected += staged.fetch(:rejected)
        persist_counters!(read, written, rejected)
      end
      persist_counters!(read, written, rejected)

      { records_read: read, records_written: written, records_rejected: rejected }
    ensure
      connector&.close
    end

    private

    attr_reader :batch

    def build_connector
      Connectors::Registry.resolve(source.adapter_type)
                          .new(source.configuration, source.credentials || {})
    end

    def prepare_tables!
      [ SchemaManager.raw_table_name(batch), SchemaManager.staging_table_name(batch) ].each do |name|
        SchemaManager.drop_table(name) if SchemaManager.table_exists?(name)
      end
      SchemaManager.create_raw_table(batch)
      SchemaManager.create_staging_table(batch)
    end

    # One parameterized INSERT per row into the raw table; the payload keeps
    # the extracted row verbatim, the provenance columns tie every record to
    # its source and batch (plan §5.2).
    def insert_raw_rows(rows, extracted_at)
      sql = <<~SQL
        INSERT INTO #{SchemaManager.quoted_table_name(SchemaManager.raw_table_name(batch))}
          (data_source_id, ingestion_batch_id, extracted_at, payload)
        VALUES ($1, $2, $3, $4)
      SQL
      raw_connection do |pg|
        rows.each do |row|
          pg.exec_params(sql, [ batch.data_source_id, batch.id, extracted_at, JSON.generate(row) ])
        end
      end
    end

    def persist_counters!(read, written, rejected)
      batch.update!(records_read: read, records_written: written, records_rejected: rejected)
    end

    def publisher
      @publisher ||= BatchPublisher.new(batch)
    end

    def source
      batch.data_source
    end

    def data_table
      batch.data_table
    end

    # The same underlying PostgreSQL connection ActiveRecord uses, so raw
    # inserts and staging savepoints share one session.
    def raw_connection
      pg = ActiveRecord::Base.connection.raw_connection
      raise BatchPublisher::PublicationError, "no database connection available" if pg.nil?

      yield pg
    end
  end
end
