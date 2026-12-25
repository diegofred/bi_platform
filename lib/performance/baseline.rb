# frozen_string_literal: true

module Performance
  # H-05 — the performance baseline harness (handoff §3–6 H-05). Seeds a
  # benchmark analytics table at a documented volume (the recorded decision
  # default of plan §25.2 #2: 1M rows per org/table until the owner provides
  # numbers), then measures:
  #
  # - dashboard-query latency: the three query shapes the report builder
  #   emits (KPI aggregate, dimension group-by, filtered group-by), run on a
  #   read-only session with the Q-04 statement timeout, reported as p50/p95
  #   against the recorded budget (p95 < 2s locally);
  # - sync latency: the staging-insert + primary-key merge publish the I-05
  #   incremental path runs (BatchPublisher#merge_publish! executes the same
  #   INSERT ... SELECT ... ON CONFLICT shape against an indexed target);
  # - the Q-04 regression: the statement timeout still cancels a
  #   pathological query under load.
  #
  # The harness is self-contained: it opens its own connection, creates and
  # drops everything it builds, and never touches metadata tables. The rake
  # task `performance:baseline` runs it at the documented volume; the
  # spec/performance suite runs it at a smaller volume to keep CI fast.
  class Baseline
    DEFAULT_ROWS = 1_000_000
    DEFAULT_RUNS = 10
    BUDGET_P95_MS = 2_000
    SYNC_ROWS = 100_000
    QUERY_TIMEOUT_MS = 5_000
    PATHOLOGICAL_TIMEOUT_MS = 500
    TABLE = "analytics.benchmark_orders"

    QUERY_SHAPES = {
      kpi_filtered_aggregate: <<~SQL,
        SELECT count(*) AS orders, sum(amount) AS revenue
        FROM #{TABLE}
        WHERE ordered_at >= $1 AND region = $2
      SQL
      dimension_group_by: <<~SQL,
        SELECT region, sum(amount) AS revenue
        FROM #{TABLE}
        WHERE status = $1
        GROUP BY region ORDER BY revenue DESC LIMIT 20
      SQL
      filtered_dimension_group_by: <<~SQL
        SELECT status, count(*) AS orders, avg(amount) AS avg_amount
        FROM #{TABLE}
        WHERE ordered_at >= $1 AND region = $2
        GROUP BY status ORDER BY orders DESC LIMIT 20
      SQL
    }.freeze

    # Per-shape bound values: every placeholder is referenced, so
    # PostgreSQL can infer each parameter's type, and every filter matches
    # seeded rows (a filter on a value the seed never writes would measure
    # an empty result, not the query shape).
    QUERY_BINDS = {
      kpi_filtered_aggregate: %i[window region],
      dimension_group_by: %i[status],
      filtered_dimension_group_by: %i[window region]
    }.freeze

    Result = Struct.new(:rows, :runs, :queries, :sync, :timeout, :budget_met, :budget_p95_ms,
                        keyword_init: true)

    class << self
      def run(rows: DEFAULT_ROWS, runs: DEFAULT_RUNS, budget_p95_ms: BUDGET_P95_MS)
        new(rows: rows, runs: runs, budget_p95_ms: budget_p95_ms).run
      end
    end

    def initialize(rows:, runs:, budget_p95_ms:)
      @rows = rows
      @runs = runs
      @budget_p95_ms = budget_p95_ms
    end

    def run
      connect
      seed!
      queries = benchmark_queries
      sync = benchmark_sync
      timeout = verify_timeout
      budget_met = queries.values.map { |shape| shape[:p95_ms] }.max < budget_p95_ms
      Result.new(rows: rows, runs: runs, queries: queries, sync: sync, timeout: timeout,
                 budget_met: budget_met, budget_p95_ms: budget_p95_ms)
    ensure
      teardown
      close
    end

    private

    attr_reader :rows, :runs, :budget_p95_ms

    # One dedicated connection, like the Q-04 executor's: the harness owns
    # its session state (timeouts, read-only mode) without touching
    # ActiveRecord's.
    def connect
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      @conn = PG.connect(
        host: config[:host], port: config[:port] || 5_432, dbname: config[:database],
        user: config[:username], password: config[:password], connect_timeout: 5
      )
    end

    def seed!
      @conn.exec("CREATE SCHEMA IF NOT EXISTS analytics")
      @conn.exec("DROP TABLE IF EXISTS #{TABLE}")
      @conn.exec(<<~SQL)
        CREATE TABLE #{TABLE} (
          id bigint NOT NULL,
          customer_id bigint NOT NULL,
          region text NOT NULL,
          status text NOT NULL,
          amount numeric NOT NULL,
          ordered_at timestamptz NOT NULL
        )
      SQL
      started = monotonic_ms
      @conn.exec(<<~SQL)
        INSERT INTO #{TABLE}
        SELECT i,
               1 + (i % 10000),
               (ARRAY['north','south','east','west'])[1 + (i % 4)],
               (ARRAY['new','paid','shipped','cancelled'])[1 + ((i / 4) % 4)],
               round((random() * 500)::numeric, 2),
               TIMESTAMPTZ '2026-01-01 00:00:00' + ((i % 365) * INTERVAL '1 day')
        FROM generate_series(1, #{rows.to_i}) AS i
      SQL
      @seed_ms = monotonic_ms - started
      # The H-05 index strategy, applied to the benchmark table exactly as a
      # published analytics table carries it: primary key (unique), cursor
      # column, and the filter/group dimension columns.
      @conn.exec("CREATE UNIQUE INDEX uq_benchmark_orders_pk ON #{TABLE} (id)")
      @conn.exec("CREATE INDEX idx_benchmark_orders_cursor ON #{TABLE} (ordered_at)")
      @conn.exec("CREATE INDEX idx_benchmark_orders_d_region ON #{TABLE} (region)")
      @conn.exec("CREATE INDEX idx_benchmark_orders_d_status ON #{TABLE} (status)")
      @conn.exec("ANALYZE #{TABLE}")
    end

    def benchmark_queries
      # The Q-04 execution shape: read-only session, statement timeout set
      # server-side, values bound as parameters.
      @conn.exec("SET default_transaction_read_only = on")
      @conn.exec("SET statement_timeout = #{QUERY_TIMEOUT_MS}")
      binds = { window: Time.utc(2026, 3, 1), region: "north", status: "paid" }
      shapes = QUERY_SHAPES.transform_values do |sql|
        values = QUERY_BINDS[QUERY_SHAPES.key(sql)].map { |key| binds.fetch(key) }
        durations = []
        last_result = nil
        runs.times do
          started = monotonic_ms
          last_result = @conn.exec_params(sql, values)
          durations << (monotonic_ms - started)
        end
        # A shape that returns nothing is measuring an empty result, not
        # the dashboard query — refuse to record it.
        rows_returned = last_result.ntuples
        raise "benchmark query returned no rows: #{sql.strip.first(80)}" if rows_returned.zero?

        { p50_ms: percentile(durations, 0.50), p95_ms: percentile(durations, 0.95),
          rows_returned: rows_returned, first_row: last_result.values.first,
          runs_ms: durations.map { |value| value.round(2) } }
      end
      @conn.exec("SET default_transaction_read_only = off")
      @conn.exec("SET statement_timeout = 0")
      shapes
    end

    # The I-05 incremental publish shape: rows are staged into a typed
    # staging table, then merged into the indexed analytics table by
    # primary-key upsert (the same statement BatchPublisher#merge_publish!
    # runs, including the unique index it maintains).
    def benchmark_sync
      @conn.exec("CREATE SCHEMA IF NOT EXISTS staging")
      @conn.exec("DROP TABLE IF EXISTS staging.benchmark_orders_stage")
      @conn.exec("CREATE TABLE staging.benchmark_orders_stage (LIKE #{TABLE})")
      staged = monotonic_ms
      @conn.exec(<<~SQL)
        INSERT INTO staging.benchmark_orders_stage
        SELECT i,
               1 + (i % 10000),
               (ARRAY['north','south','east','west'])[1 + (i % 4)],
               (ARRAY['new','paid','shipped','cancelled'])[1 + ((i / 4) % 4)],
               round((random() * 500)::numeric, 2),
               TIMESTAMPTZ '2026-01-01 00:00:00' + ((i % 365) * INTERVAL '1 day')
        FROM generate_series(1, #{SYNC_ROWS}) AS i
      SQL
      staging_insert_ms = monotonic_ms - staged
      merged = monotonic_ms
      @conn.exec(<<~SQL)
        INSERT INTO #{TABLE}
        SELECT * FROM staging.benchmark_orders_stage
        ON CONFLICT (id) DO UPDATE SET
          customer_id = EXCLUDED.customer_id,
          region = EXCLUDED.region,
          status = EXCLUDED.status,
          amount = EXCLUDED.amount,
          ordered_at = EXCLUDED.ordered_at
      SQL
      merge_publish_ms = monotonic_ms - merged
      @conn.exec("DROP TABLE staging.benchmark_orders_stage")
      { staged_rows: SYNC_ROWS, staging_insert_ms: staging_insert_ms,
        merge_publish_ms: merge_publish_ms, seed_ms: @seed_ms }
    end

    # Q-04 regression (H-05 AC 3): the statement timeout still cancels a
    # pathological query against the seeded volume. A three-way cross join
    # of the benchmark table cannot finish inside the timeout; PostgreSQL
    # itself must cancel it.
    def verify_timeout
      @conn.exec("SET statement_timeout = #{PATHOLOGICAL_TIMEOUT_MS}")
      started = monotonic_ms
      cancelled = begin
        @conn.exec("SELECT count(*) FROM #{TABLE} a, #{TABLE} b, #{TABLE} c")
        false
      rescue PG::QueryCanceled
        true
      end
      elapsed_ms = monotonic_ms - started
      @conn.exec("SET statement_timeout = 0")
      raise "pathological query was not cancelled by the #{PATHOLOGICAL_TIMEOUT_MS}ms timeout" unless cancelled

      { cancelled: cancelled, timeout_ms: PATHOLOGICAL_TIMEOUT_MS, elapsed_ms: elapsed_ms }
    end

    def percentile(durations, fraction)
      sorted = durations.sort
      index = (fraction * (sorted.size - 1)).floor
      sorted[index]
    end

    def monotonic_ms
      Process.clock_gettime(Process::CLOCK_MONOTONIC) * 1_000
    end

    def teardown
      @conn&.exec("DROP TABLE IF EXISTS staging.benchmark_orders_stage")
      @conn&.exec("DROP TABLE IF EXISTS #{TABLE}")
    rescue PG::Error
      nil
    end

    def close
      @conn&.close
    rescue PG::Error
      nil
    ensure
      @conn = nil
    end
  end
end
