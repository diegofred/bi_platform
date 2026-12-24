require "rails_helper"

RSpec.describe QueryEngine::Executor do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  before do
    create(:membership, user: user, organization: organization, role: "analyst")
    create(:dimension, dataset: dataset, name: "name", field_name: "name", data_type: "string")
    create(:dimension, dataset: dataset, name: "updated_at", field_name: "updated_at", data_type: "datetime")
    create(:dimension, dataset: dataset, name: "active", field_name: "active", data_type: "boolean")
    create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
    create(:metric, dataset: dataset, name: "transaction_count", field_name: "id", aggregation: "COUNT")
    dataset.update!(status: "active")
    materialize_fixture_table!
  end

  # A real materialized analytics table (S-04 shape) in the local database —
  # the executor's integration target. Built directly instead of through the
  # ingestion pipeline (materialization is S-04's tested domain), and committed
  # on a dedicated connection: the executor runs on its own connection, which
  # cannot see the test transaction's uncommitted DDL/DML.
  def fixture_connection
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    @fixture_connection ||= PG.connect(dbname: config[:database], host: config[:host], user: config[:username])
  end

  def materialize_fixture_table!
    qualified = Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")
    fixture_connection.exec("CREATE SCHEMA IF NOT EXISTS analytics")
    fixture_connection.exec("DROP TABLE IF EXISTS #{qualified}")
    fixture_connection.exec(<<~SQL)
      CREATE TABLE #{qualified} (
        id integer PRIMARY KEY,
        name text NOT NULL,
        amount integer NOT NULL,
        active boolean NOT NULL,
        updated_at timestamp NOT NULL
      )
    SQL
    25.times do |i|
      fixture_connection.exec_params(
        "INSERT INTO #{qualified} VALUES ($1, $2, $3, $4, $5)",
        [ i + 1, "item #{i + 1}", (i + 1) * 10, i.even?, Time.utc(2026, 1, 1) + i * 3_600 ]
      )
    end
  end

  after do
    fixture_connection.exec("DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}")
    fixture_connection.close
    @fixture_connection = nil
  end

  def definition_for(payload)
    QueryEngine::Definition.new(payload.reverse_merge("dataset" => dataset.slug))
  end

  def built(payload)
    QueryEngine::SqlBuilder.build(definition_for(payload), organization: organization)
  end

  def authorizer
    QueryEngine::PolicyAuthorizer.new(user)
  end

  def run(payload, **options)
    described_class.execute_definition(definition_for(payload), organization: organization,
                                       user: user, authorizer: authorizer, **options)
  end

  def last_execution
    QueryExecution.order(:id).last
  end

  it "returns normalized typed results for a query against local analytics data (AC 1)" do
    result = run({ "dimensions" => [ "name" ], "metrics" => [ "total_revenue" ],
                   "sort" => [ { "field" => "name", "direction" => "asc" } ] })

    expect(result.columns).to eq([
      { name: "name", type: "string" }, { name: "total_revenue", type: "integer" }
    ])
    expect(result.row_count).to eq(25)
    expect(result.rows.first).to eq([ "item 1", 10 ])
    expect(result.rows.last).to eq([ "item 9", 90 ]) # lexicographic: "item 9" sorts last
    expect(result.truncated).to be(false)
    expect(result.duration_ms).to be_a(Integer)
  end

  it "normalizes datetime and boolean dimensions to JSON-safe values (AC 1)" do
    result = run({ "dimensions" => [ "updated_at", "active" ],
                   "sort" => [ { "field" => "updated_at", "direction" => "asc" } ] })

    expect(result.columns.map { |column| column[:type] }).to eq(%w[datetime boolean])
    expect(result.rows.first[0]).to be_a(String).and(start_with("2026-01-01T00:00:00"))
    expect(result.rows.first[1]).to be(true).or be(false)
  end

  describe "row limit (AC 2)" do
    it "truncates at the hard cap and flags it in the result and the record" do
      result = run({ "dimensions" => [ "name" ], "metrics" => [ "total_revenue" ] }, max_rows: 10)

      expect(result.row_count).to eq(10)
      expect(result.truncated).to be(true)
      expect(last_execution.rows_returned).to eq(10)
      expect(last_execution.metadata["truncated"]).to be(true)
    end

    it "does not flag truncation when the result fits" do
      result = run({ "dimensions" => [ "name" ], "metrics" => [ "total_revenue" ] }, max_rows: 100)

      expect(result.row_count).to eq(25)
      expect(result.truncated).to be(false)
      expect(last_execution.metadata["truncated"]).to be(false)
    end

    it "applies the cap database-side even when the definition carries a larger limit" do
      result = run({ "dimensions" => [ "name" ], "limit" => 500 }, max_rows: 5)

      expect(result.row_count).to eq(5)
      expect(result.truncated).to be(true)
    end
  end

  describe "statement timeout (AC 2)" do
    it "cancels a long query, records the failure and raises a safe error" do
      sleeper = QueryEngine::SqlBuilder::BuiltQuery.new(
        sql: "SELECT pg_sleep(10) AS sleeper", binds: [], dataset: dataset
      )

      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect {
        described_class.execute(sleeper, organization: organization, user: user,
                                authorizer: authorizer, statement_timeout_ms: 500)
      }.to raise_error(QueryEngine::ExecutionError) do |error|
        expect(error.code).to eq(:query_timeout)
        expect(error.message).not_to include("pg_sleep")
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start

      expect(elapsed).to be < 5
      expect(last_execution).to be_failed
      expect(last_execution.error_code).to eq("query_timeout")
      expect(last_execution.rows_returned).to eq(0)
      expect(last_execution.metadata["statement_timeout_ms"]).to eq(500)
    end
  end

  describe "execution recording (AC 3)" do
    it "records one succeeded row with the §7.5 fields and server-built metadata" do
      result = run({ "dimensions" => [ "name" ], "metrics" => [ "total_revenue" ] })

      execution = result.execution
      expect(execution).to eq(last_execution)
      expect(execution).to be_succeeded
      expect(execution.user_id).to eq(user.id)
      expect(execution.dataset_id).to eq(dataset.id)
      expect(execution.organization_id).to eq(organization.id)
      expect(execution.report_id).to be_nil
      expect(execution.started_at).to be_present
      expect(execution.completed_at).to be_present
      expect(execution.duration_ms).to be_a(Integer)
      expect(execution.rows_returned).to eq(25)
      expect(execution.cache_hit).to be(false)
      expect(execution.metadata["sql"]).to include(%(SUM("amount")))
      expect(execution.metadata["target"]).to eq("materialized_table")
      expect(execution.metadata["dataset_version"]).to eq(dataset.current_version)
    end

    it "never stores credentials or sensitive payloads in metadata" do
      result = run({ "dimensions" => [ "name" ] })

      expect(result.execution.metadata.keys).to contain_exactly(
        "statement_timeout_ms", "max_rows", "target", "dataset_version", "sql", "truncated"
      )
      expect(result.execution.metadata.values.map(&:to_s).join).not_to match(/password|secret|credential/i)
    end

    it "records a failed row for a query error, with details only in metadata" do
      broken = QueryEngine::SqlBuilder::BuiltQuery.new(
        sql: "SELECT * FROM analytics.ds#{dataset.id}::bogus_cast", binds: [], dataset: dataset
      )

      expect {
        described_class.execute(broken, organization: organization, user: user, authorizer: authorizer)
      }.to raise_error(QueryEngine::ExecutionError) do |error|
        expect(error.code).to eq(:query_failed)
        expect(error.message).to eq("the query failed to execute")
      end

      expect(last_execution).to be_failed
      expect(last_execution.error_code).to eq("query_failed")
      expect(last_execution.metadata["error_details"]).to be_present
    end
  end

  describe "authorization before execution (AC 4)" do
    let(:viewer) { create(:user) }

    before { create(:membership, user: viewer, organization: organization, role: "viewer") }

    it "denies a user without dataset permission before any SQL runs" do
      # The analytics table is dropped: if the executor ran the query anyway,
      # the error would be :dataset_not_materialized, not authorization.
      # Dropped on the fixture connection so the committed state (which the
      # gate and a live execution would both see) has no table.
      fixture_connection.exec(
        "DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}"
      )

      expect {
        described_class.execute_definition(definition_for("dimensions" => [ "name" ]),
                                           organization: organization, user: viewer,
                                           authorizer: QueryEngine::PolicyAuthorizer.new(viewer))
      }.to raise_error(QueryEngine::ExecutionError) do |error|
        expect(error.code).to eq(:dataset_not_authorized)
        expect(error.message).to eq("you are not authorized to query this dataset")
      end

      expect(last_execution).to be_failed
      expect(last_execution.error_code).to eq("dataset_not_authorized")
      expect(last_execution.rows_returned).to eq(0)
    end

    it "authorizes an analyst through the Pundit-backed authorizer" do
      result = run({ "dimensions" => [ "name" ] })

      expect(result.row_count).to eq(25)
    end

    it "re-checks the authorizer on the execute path so a built query cannot bypass it" do
      denying = instance_double(QueryEngine::PolicyAuthorizer, dataset_authorized?: false,
                                                              field_authorized?: false)

      expect {
        described_class.execute(built("dimensions" => [ "name" ]), organization: organization,
                                user: user, authorizer: denying)
      }.to raise_error(QueryEngine::ExecutionError) { |error| expect(error.code).to eq(:dataset_not_authorized) }
    end
  end

  describe "read-only execution (AC 5)" do
    it "runs the session with transaction_read_only on" do
      executor = described_class.new(organization: organization, user: user, authorizer: authorizer)

      expect(executor.send(:connection).exec("SHOW transaction_read_only").getvalue(0, 0)).to eq("on")
      executor.send(:close_connection)
    end

    it "fails an attempted write through the executor's connection" do
      executor = described_class.new(organization: organization, user: user, authorizer: authorizer)

      expect {
        executor.send(:connection).exec_params(
          "INSERT INTO #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")} VALUES (99, 'x', 1, true, now())"
        )
      }.to raise_error(PG::Error, /read-only transaction/i)
      executor.send(:close_connection)
    end
  end

  describe "materialization gates" do
    it "refuses a stale dataset until it is re-materialized (S-04 contract)" do
      dataset.update!(status: "stale")

      expect {
        run({ "dimensions" => [ "name" ] })
      }.to raise_error(QueryEngine::ExecutionError) { |error| expect(error.code).to eq(:dataset_stale) }

      expect(last_execution).to be_failed
      expect(last_execution.error_code).to eq("dataset_stale")
    end

    it "refuses a materialized dataset whose analytics table does not exist" do
      fixture_connection.exec(
        "DROP TABLE #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}"
      )

      expect {
        run({ "dimensions" => [ "name" ] })
      }.to raise_error(QueryEngine::ExecutionError) do |error|
        expect(error.code).to eq(:dataset_not_materialized)
      end

      expect(last_execution).to be_failed
      expect(last_execution.error_code).to eq("dataset_not_materialized")
    end
  end

  describe "query cache (Q-05)" do
    let(:payload) { { "dimensions" => [ "name" ], "metrics" => [ "total_revenue" ] } }

    it "serves the second identical query from the cache and records cache_hit (AC 2)" do
      first = run(payload)
      second = run(payload)

      expect(first.execution.cache_hit).to be(false)
      expect(second.execution.cache_hit).to be(true)
      expect(second.rows).to eq(first.rows)
      expect(second.columns).to eq(first.columns)
      expect(second.row_count).to eq(first.row_count)
      expect(second.truncated).to be(false)
      expect(QueryExecution.where(cache_hit: true).count).to eq(1)
    end

    it "does not serve an entry cached for another role (no stale elevated results, AC 4)" do
      run(payload)
      user.memberships.find_by(organization: organization).update!(role: "viewer")

      expect { run(payload) }.to raise_error(QueryEngine::ExecutionError) do |error|
        expect(error.code).to eq(:dataset_not_authorized)
      end
      expect(last_execution).to be_failed
    end

    it "re-checks the materialization gates before serving a cached entry" do
      run(payload)
      dataset.update!(status: "stale")

      expect { run(payload) }.to raise_error(QueryEngine::ExecutionError) do |error|
        expect(error.code).to eq(:dataset_stale)
      end
      expect(last_execution).to be_failed
    end

    it "does not serve a cached entry after a definition change (version bump + invalidation)" do
      run(payload)
      dataset.update!(definition: dataset.definition.merge("refreshed" => true))
      dataset.update!(status: "active")

      second = run(payload)

      expect(second.execution.cache_hit).to be(false)
      expect(QueryEngine::CacheManager.count_for_dataset(dataset)).to eq(1)
    end
  end

  it "raises a stable error for an unknown dataset" do
    expect {
      described_class.execute_definition(definition_for("dataset" => "nope", "dimensions" => [ "name" ]),
                                         organization: organization, user: user, authorizer: authorizer)
    }.to raise_error(QueryEngine::ResolutionError) { |error| expect(error.code).to eq(:unknown_dataset) }
  end
end
