module DataModeling
  # S-05 — Sample rows from a dataset's materialized analytics table
  # (plan §15 preview endpoint). The table name is built from internal ids
  # and validated + quoted through Ingestion::SchemaManager (I-03); the
  # column list comes from the current version's schema snapshot and every
  # identifier is validated before quoting, so no caller-supplied string can
  # change the shape of the query. The limit is a coerced, capped integer.
  #
  # Tenant scoping is the caller's job (the controller resolves the dataset
  # through Current.organization); the service only ever reads the one
  # analytics table the dataset itself materialized (analytics.ds<id>, S-04).
  class DatasetPreview
    PreviewError = Class.new(StandardError)

    DEFAULT_LIMIT = 20
    MAX_LIMIT = 100

    def initialize(dataset, limit: DEFAULT_LIMIT)
      @dataset = dataset
      @limit = clamp_limit(limit)
    end

    # Returns { columns:, rows:, limit: } for a materialized dataset.
    # Raises PreviewError with a safe, actionable message when there is
    # nothing to preview (no schema, not materialized, or a live-view
    # dataset — live queries arrive with the query engine, Q-04).
    def call
      columns = snapshot_columns
      raise PreviewError, "the dataset has no schema to preview" if columns.empty?
      if dataset.view?
        raise PreviewError,
              "view datasets are queried live; live preview arrives with the query engine"
      end

      qualified = Ingestion::SchemaManager.validate_qualified_name!("analytics.ds#{dataset.id}")
      unless Ingestion::SchemaManager.table_exists?(qualified)
        raise PreviewError, "the dataset has not been materialized yet"
      end

      { columns: columns, rows: fetch_rows(columns, qualified), limit: limit }
    end

    private

    attr_reader :dataset, :limit

    # The materialized columns are the version's snapshot fields (the S-04
    # recorded rule), so the preview selects exactly the published columns —
    # never SELECT *.
    def snapshot_columns
      snapshot = dataset.dataset_versions.find_by(version: dataset.current_version)&.schema_snapshot
      Array(snapshot&.dig("tables")).flat_map { |table| Array(table["columns"]).map { |column| column["name"] } }
    end

    def fetch_rows(columns, qualified)
      select = columns.map { |name| quote_column(name) }.join(", ")
      ActiveRecord::Base.connection.select_all(
        "SELECT #{select} FROM #{Ingestion::SchemaManager.quoted_table_name(qualified)} LIMIT #{limit}"
      ).to_a
    end

    def quote_column(name)
      ActiveRecord::Base.connection.quote_column_name(
        Ingestion::SchemaManager.validate_identifier!(name)
      )
    end

    def clamp_limit(limit)
      Integer(limit).clamp(1, MAX_LIMIT)
    rescue ArgumentError, TypeError
      DEFAULT_LIMIT
    end
  end
end
