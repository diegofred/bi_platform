module QueryEngine
  # Q-04 — execution failures carry a stable code the API surfaces (plan §15),
  # the same convention ResolutionError established. Messages are safe for end
  # users: no SQL text, no database internals, no credentials (plan §11.4).
  class ExecutionError < StandardError
    attr_reader :code

    def initialize(code, message)
      @code = code
      super(message)
    end
  end

  # Q-04 — the execution boundary (plan §11.1 "Query Limits" → "Execution" →
  # "Result Formatter"): runs the SQL the Q-03 builder produced against the
  # analytics database with every §11.4 limit in force, and records one
  # QueryExecution per attempt (plan §7.5).
  #
  # Security shape:
  # - Authorization runs before anything executes: dataset permission is the
  #   Pundit-backed authorizer's call, and a denial is recorded like any
  #   other failed execution (Q-04 AC 4).
  # - The statement runs on a dedicated read-only connection
  #   (default_transaction_read_only=on) with a statement timeout — a write
  #   attempt or a long query is cancelled by PostgreSQL itself (AC 2, AC 5).
  # - A hard row cap is applied database-side by wrapping the built SELECT
  #   (never SELECT * past the cap, no unbounded result ever reaches Ruby);
  #   truncation is flagged in the result and the execution metadata (AC 2).
  # - Errors are sanitized: the user gets a fixed safe message, the raw
  #   database error goes only to the execution record's metadata.
  class Executor
    DEFAULT_STATEMENT_TIMEOUT_MS = 5_000
    DEFAULT_MAX_ROWS = 1_000
    CONNECT_TIMEOUT_S = 5

    Result = Struct.new(:columns, :rows, :row_count, :truncated, :duration_ms, :execution,
                        keyword_init: true)

    class << self
      # The full pipeline for a definition (Q-06's entry point): authorize →
      # build (the resolvers re-run the authorizer per field) → execute.
      # Q-05 — the definition-level path is cache-aware: a hit skips the
      # build/execute but still re-checks authorization and the
      # materialization gates (see #execute_with_cache), and records a
      # cache_hit QueryExecution like any other attempt.
      def execute_definition(definition, organization:, user: nil,
                             authorizer: QueryEngine::FieldAuthorizer::ALLOW_ALL, report: nil,
                             statement_timeout_ms: DEFAULT_STATEMENT_TIMEOUT_MS,
                             max_rows: DEFAULT_MAX_ROWS)
        executor = new(organization: organization, user: user, authorizer: authorizer,
                       report: report, statement_timeout_ms: statement_timeout_ms, max_rows: max_rows)
        executor.pre_authorize!(definition)
        dataset = organization.datasets.find_by(slug: definition.dataset)
        if dataset.nil? || !CacheManager.enabled?
          built = SqlBuilder.build(definition, organization: organization, authorizer: authorizer)
          return executor.call(built)
        end

        executor.execute_with_cache(definition, dataset)
      end

      # Executes an already-built query; the authorizer is re-checked here so
      # no caller can skip it by handing over a built statement.
      def execute(built, organization:, user: nil, authorizer: QueryEngine::FieldAuthorizer::ALLOW_ALL,
                  report: nil, statement_timeout_ms: DEFAULT_STATEMENT_TIMEOUT_MS,
                  max_rows: DEFAULT_MAX_ROWS)
        new(organization: organization, user: user, authorizer: authorizer, report: report,
            statement_timeout_ms: statement_timeout_ms, max_rows: max_rows).call(built)
      end
    end

    def initialize(organization:, user: nil, authorizer: QueryEngine::FieldAuthorizer::ALLOW_ALL, report: nil,
                   statement_timeout_ms: DEFAULT_STATEMENT_TIMEOUT_MS, max_rows: DEFAULT_MAX_ROWS)
      @organization = organization
      @user = user
      @authorizer = authorizer
      @report_id = report.is_a?(Integer) ? report : report&.id
      @statement_timeout_ms = Integer(statement_timeout_ms)
      @max_rows = Integer(max_rows)
      @started_at = Time.current
    end

    # Q-04 AC 4 — authorization runs before anything else, and a denial is
    # recorded like any other failed execution. An unknown dataset is left to
    # SqlBuilder's stable :unknown_dataset code (there is no dataset row to
    # record against).
    def pre_authorize!(definition)
      dataset = organization.datasets.find_by(slug: definition.dataset)
      return if dataset.nil? || authorizer.dataset_authorized?(dataset)

      record_failure!(dataset, "dataset_not_authorized")
      raise ExecutionError.new(:dataset_not_authorized, "you are not authorized to query this dataset")
    end

    def call(built)
      @built = built
      authorize!(built.dataset)
      gate!(built.dataset)
      run_and_record(built)
    ensure
      close_connection
    end

    # Q-05 — the cached definition path. On a miss the block runs the normal
    # build → authorize → gate → execute pipeline and the normalized result
    # is stored. On a hit the stored result is served, but authorization and
    # the materialization gates are re-checked first, so a cached entry can
    # never bypass the Q-04 safety invariants (a denial is recorded and
    # raised exactly as on the live path).
    def execute_with_cache(definition, dataset)
      result, cache_hit = CacheManager.fetch_or_execute(
        definition: definition, dataset: dataset, organization: organization,
        user: user, authorizer: authorizer, max_rows: max_rows
      ) do
        built = SqlBuilder.build(definition, organization: organization, authorizer: authorizer)
        call(built)
      end
      # H-02 — §21.2: cache hit ratio is the hit/miss event ratio per dataset.
      Observability::Metrics.record(
        cache_hit ? "query.cache_hit" : "query.cache_miss", value: 1,
        labels: { organization_id: organization.id, dataset_id: dataset.id }
      )
      return serve_from_cache!(dataset, result) if cache_hit

      result
    end

    def serve_from_cache!(dataset, result)
      authorize!(dataset)
      gate!(dataset)
      record_cache_hit!(dataset, result)
    end

    def run_and_record(built)
      raw = execute_readonly(built)
      formatted = ResultFormatter.format(raw)
      truncated = formatted[:row_count] > max_rows
      rows = truncated ? formatted[:rows].first(max_rows) : formatted[:rows]
      execution = record_success!(built.dataset, rows.size, truncated)
      # H-02 — §21.2: query execution time per dataset.
      Observability::Metrics.record(
        "query.duration_ms", value: duration_ms,
        labels: { organization_id: organization.id, dataset_id: built.dataset.id, status: "succeeded" }
      )

      Result.new(columns: formatted[:columns], rows: rows, row_count: rows.size,
                 truncated: truncated, duration_ms: duration_ms, execution: execution)
    rescue PG::QueryCanceled
      record_failure!(built.dataset, "query_timeout")
      raise ExecutionError.new(:query_timeout, "the query exceeded the statement timeout and was cancelled")
    rescue PG::Error => e
      record_failure!(built.dataset, "query_failed", error_details: e.message)
      raise ExecutionError.new(:query_failed, "the query failed to execute")
    rescue ExecutionError
      record_failure!(built.dataset, "connection_failed")
      raise
    end

    private

    attr_reader :organization, :user, :authorizer, :report_id, :statement_timeout_ms, :max_rows,
                :started_at

    def authorize!(dataset)
      return if authorizer.dataset_authorized?(dataset)

      record_failure!(dataset, "dataset_not_authorized")
      raise ExecutionError.new(:dataset_not_authorized, "you are not authorized to query this dataset")
    end

    # A stale dataset's fields no longer match its published content (S-04):
    # querying it would silently answer from old data, so it is refused until
    # re-materialization. A materialized dataset without its analytics table
    # has nothing to query; view datasets are live and need no gate.
    def gate!(dataset)
      if dataset.stale?
        record_failure!(dataset, "dataset_stale")
        raise ExecutionError.new(:dataset_stale,
                                 "the dataset definition changed and must be re-materialized before it can be queried")
      end
      return if dataset.view?

      qualified = Ingestion::SchemaManager.validate_qualified_name!("analytics.ds#{dataset.id}")
      return if Ingestion::SchemaManager.table_exists?(qualified)

      record_failure!(dataset, "dataset_not_materialized")
      raise ExecutionError.new(:dataset_not_materialized, "the dataset has not been materialized yet")
    end

    # The built SELECT is wrapped, not modified: the hard row cap becomes the
    # outer LIMIT (max_rows + 1 reveals truncation without ever materializing
    # an unbounded result), while the builder's own placeholders stay intact.
    def execute_readonly(built)
      capped = "SELECT * FROM (#{built.sql}) AS limited LIMIT $#{built.binds.size + 1}"
      connection.exec_params(capped, built.binds + [ max_rows + 1 ])
    end

    # Dedicated connection with the §11.4 limits enforced by the server
    # itself: the session is read-only (a write attempt fails) and the
    # statement timeout cancels long queries. TLS is used when offered
    # (sslmode "prefer"); verification is never disabled.
    def connection
      @connection ||= begin
        config = ActiveRecord::Base.connection_db_config.configuration_hash
        PG.connect(
          host: config[:host],
          port: config[:port] || 5_432,
          dbname: config[:database],
          user: config[:username],
          password: config[:password],
          connect_timeout: CONNECT_TIMEOUT_S,
          sslmode: "prefer",
          options: "-c default_transaction_read_only=on -c statement_timeout=#{statement_timeout_ms}"
        ).tap { |conn| conn.type_map_for_results = PG::BasicTypeMapForResults.new(conn) }
      rescue PG::Error
        raise ExecutionError.new(:connection_failed, "could not connect to the analytics database")
      end
    end

    def close_connection
      @connection&.close
    rescue PG::Error
      nil
    ensure
      @connection = nil
    end

    def record_success!(dataset, row_count, truncated)
      QueryExecution.create!(
        user: user, dataset: dataset, report_id: report_id,
        status: "succeeded", started_at: started_at, completed_at: Time.current,
        duration_ms: duration_ms, rows_returned: row_count, cache_hit: false,
        metadata: execution_metadata(truncated: truncated)
      )
    end

    # Q-05 AC 2 — a cache hit is recorded like any other attempt
    # (cache_hit=true). No SQL ran, so the metadata carries the same
    # server-built context minus the statement text.
    def record_cache_hit!(dataset, result)
      QueryExecution.create!(
        user: user, dataset: dataset, report_id: report_id,
        status: "succeeded", started_at: started_at, completed_at: Time.current,
        duration_ms: duration_ms, rows_returned: result[:row_count], cache_hit: true,
        metadata: execution_metadata(dataset: dataset)
      ).then do |execution|
        Result.new(columns: result[:columns], rows: result[:rows], row_count: result[:row_count],
                   truncated: result[:truncated], duration_ms: duration_ms, execution: execution)
      end
    end

    def record_failure!(dataset, error_code, error_details: nil)
      # H-02 — §21.2: failed/cancelled query events, with the stable error
      # code (no SQL text, no database internals — plan §11.4).
      Observability::Metrics.record(
        "query.failed", value: 1,
        labels: { organization_id: organization.id, dataset_id: dataset&.id, code: error_code.to_s }
      )
      QueryExecution.create!(
        user: user, dataset: dataset, report_id: report_id,
        status: "failed", started_at: started_at, completed_at: Time.current,
        duration_ms: duration_ms, rows_returned: 0, cache_hit: false,
        error_code: error_code, metadata: execution_metadata(error_details: error_details)
      )
    end

    # Server-built context only: the parameterized SQL text carries no
    # secrets (values are bound, never interpolated), and no result payloads
    # are ever stored (plan §7.5). A cache hit passes the dataset explicitly
    # (nothing was built) and carries no statement text.
    def execution_metadata(dataset: @built&.dataset, truncated: nil, error_details: nil)
      {
        "statement_timeout_ms" => statement_timeout_ms,
        "max_rows" => max_rows,
        "target" => dataset&.materialization_strategy,
        "dataset_version" => dataset&.current_version,
        "sql" => @built&.sql
      }.tap do |metadata|
        metadata["truncated"] = truncated unless truncated.nil?
        metadata["error_details"] = error_details.first(500) if error_details
      end
    end

    def duration_ms
      ((Time.current - started_at) * 1_000).round
    end
  end

  # Q-04 AC 4 — the Pundit-backed authorizer the execution path passes to the
  # resolvers and the executor. Dataset permission is DatasetPolicy#show?
  # (plan §6.2 role matrix); the tenant context is resolved server-side from
  # the dataset's own organization for the duration of the check, so the
  # authorizer also works in job/service contexts where no HTTP tenant
  # context exists (T-02 rule: never from client-sent identifiers).
  class PolicyAuthorizer
    def initialize(user)
      @user = user
    end

    def dataset_authorized?(dataset)
      with_tenant(dataset.organization) { DatasetPolicy.new(@user, dataset).show? }
    end

    # Field-level query permissions do not exist yet (the modeling policies
    # gate definition management, not field reads); the default allows every
    # resolved field. R-07 revisits this when global filters land.
    def field_authorized?(_field) = true

    private

    def with_tenant(organization)
      previous = Current.organization
      Current.organization = organization
      yield
    ensure
      Current.organization = previous
    end
  end
end
