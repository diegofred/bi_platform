require "rails_helper"

# H-04 — Consolidated adversarial security suite (plan §19.2), system level.
#
# Every §19.2 critical case mapped to its automated proof:
#
#    1. Two organizations with same-named resources ... spec/requests/tenant_isolation_spec.rb
#       (T-04 harness over Membership/DataSource/Dataset/Report/Dashboard),
#       spec/requests/queries_spec.rb (same-named dataset slug),
#       spec/requests/security_spec.rb (cross-tenant access matrix)
#    2. Using another tenant's dataset ................ tenant_isolation_spec.rb (Dataset resource)
#       + spec/requests/security_spec.rb (dataset/query/field matrix rows)
#    3. Invalid credentials ........................... HERE (test_connection job against the
#       real local PostgreSQL) + spec/requests/security_spec.rb (secrets never in responses)
#    4. API rate limit ................................ spec/requests/rate_limiting_spec.rb (H-03)
#    5. Source disappears during ingestion ............ HERE (SyncDataSourceJob end to end)
#       + spec/services/data_modeling/dataset_builder_spec.rb (case 5)
#    6. Schema changes ................................ HERE (schema drift between syncs)
#       + spec/services/ingestion/batch_publisher_spec.rb (swap-failure rollback)
#    7. Repeated incremental cursor ................... HERE (incremental re-run end to end)
#       + spec/services/ingestion/batch_publisher_spec.rb (case 7 idempotency)
#    8. Duplicate job ................................. HERE (active-sync lock)
#       + spec/jobs/ingestion_reliable_spec.rb (I-09 duplicate protection)
#    9. Partially failed import ....................... HERE (row-level rejection end to end)
#       + spec/services/ingestion/batch_publisher_spec.rb (AC 4 refusals)
#   10. Query too costly .............................. HERE (statement timeout end to end)
#       + spec/services/query_engine/executor_spec.rb (AC 2)
#   11. Unknown field ................................. spec/requests/queries_spec.rb
#       + spec/requests/security_spec.rb (hostile field names)
#   12. Filter with malicious value ................... spec/requests/security_spec.rb (every
#       client-input surface) + spec/services/query_engine/filter_builder_spec.rb
#   13. Dashboard with revoked report ................. HERE (read mode end to end)
#       + spec/requests/dashboards_spec.rb + spec/models/dashboard_widget_spec.rb
#   14. Dataset version change breaking a report ...... HERE (run fails safe, pin kept)
#       + spec/models/report_spec.rb (§12.3 pinning)
RSpec.describe "Security critical cases (plan §19.2)" do
  describe "case 3 — invalid credentials (end to end)" do
    let(:organization) { create(:organization) }
    let(:admin) { create(:user) }
    let(:source) do
      create(:data_source, organization:, adapter_type: "postgresql",
                           configuration: ConnectorTestDatabase.reader_configuration,
                           credentials: { "username" => ConnectorTestDatabase::ROLE,
                                          "password" => "definitely-not-the-password" })
    end

    before do
      create(:membership, organization:, user: admin, role: "admin")
      ConnectorTestDatabase.reset
    end

    it "records a safe failure that carries no secret and no connection string" do
      TestDataSourceConnectionJob.perform_now(organization.id, source.id, admin.id)

      expect(source.reload.last_test_outcome).to eq("failed")
      expect(source.last_test_error).to be_present
      expect(source.last_test_error).not_to include("definitely-not-the-password")
      expect(source.last_test_error).not_to include(ConnectorTestDatabase::PASSWORD)
      expect(source.last_test_error).not_to include("postgres://")
      expect(source.last_tested_at).to be_nil
    end
  end

  describe "connector SSRF at the job boundary (D-07)" do
    let(:organization) { create(:organization) }
    let(:admin) { create(:user) }

    before do
      create(:membership, organization:, user: admin, role: "admin")
      ConnectorTestDatabase.reset
    end

    def rest_source(base_url)
      create(:data_source, organization:, adapter_type: "rest_api",
                           configuration: { "base_url" => base_url, "path" => "/items" },
                           credentials: { "bearer_token" => "ssrf-test-token" })
    end

    it "refuses the cloud metadata endpoint before any request is made" do
      source = rest_source("http://169.254.169.254/latest/meta-data/")

      TestDataSourceConnectionJob.perform_now(organization.id, source.id, admin.id)

      expect(source.reload.last_test_outcome).to eq("failed")
      expect(source.last_test_error).to include("refused")
      expect(source.last_test_error).to include("blocked")
      expect(source.last_test_error).not_to include("ssrf-test-token")
    end

    it "refuses a loopback target that is not allowlisted" do
      source = rest_source("http://127.0.0.1:9200/")

      TestDataSourceConnectionJob.perform_now(organization.id, source.id, admin.id)

      expect(source.reload.last_test_outcome).to eq("failed")
      expect(source.last_test_error).to include("refused")
      expect(source.last_test_error).not_to include("ssrf-test-token")
    end
  end

  describe "ingestion adversarial cases (5, 6, 7, 8, 9)", type: :job do
    let(:organization) { create(:organization) }
    let(:admin) { create(:user) }
    let(:source) do
      create(:data_source, organization:, adapter_type: "postgresql",
                           configuration: ConnectorTestDatabase.reader_configuration,
                           credentials: ConnectorTestDatabase.reader_credentials)
    end
    let(:items_table) do
      create(:data_table, data_source: source, organization: organization,
                          table_name: "connector_items", columns_metadata: item_columns,
                          selected_for_ingestion: true)
    end

    before do
      create(:membership, organization:, user: admin, role: "admin")
      ConnectorTestDatabase.reset
      items_table
    end

    def item_columns
      [
        { "name" => "id", "type" => "integer", "nullable" => false },
        { "name" => "name", "type" => "text", "nullable" => false },
        { "name" => "amount", "type" => "integer", "nullable" => false },
        { "name" => "updated_at", "type" => "timestamp without time zone", "nullable" => false }
      ]
    end

    def run_sync
      perform_enqueued_jobs do
        SyncDataSourceJob.perform_now(organization.id, source.id, admin.id, [ items_table.id ])
      end
    end

    def analytics_rows
      target = Ingestion::SchemaManager.analytics_table_name(items_table)
      ActiveRecord::Base.connection.select_all(
        "SELECT * FROM #{Ingestion::SchemaManager.quoted_table_name(target)} ORDER BY id"
      ).to_a
    end

    # Mutates the local PG fixture directly (the connector is read-only, so
    # the pipeline itself never writes to the source).
    def mutate_source
      pg = PG.connect(dbname: ConnectorTestDatabase::DATABASE)
      yield pg
    ensure
      pg&.close
    end

    it "keeps the previous analytics content when the source table disappears (case 5)" do
      run_sync
      expect(analytics_rows.size).to eq(ConnectorTestDatabase::ITEM_COUNT)

      mutate_source { |pg| pg.exec("DROP TABLE connector_items") }
      run_sync

      expect(IngestionBatch.order(:id).last.status).to eq("failed")
      expect(SyncJob.order(:id).last.status).to eq("failed")
      expect(analytics_rows.size).to eq(ConnectorTestDatabase::ITEM_COUNT)
      # The recorded failure never carries the source credentials.
      expect(SyncJob.order(:id).last.error_summary)
        .not_to include(ConnectorTestDatabase::PASSWORD)
    end

    it "fails safely and keeps the previous materialization when the source schema drifts (case 6)" do
      run_sync
      original_rows = analytics_rows

      mutate_source do |pg|
        pg.exec("ALTER TABLE connector_items ADD COLUMN extra integer")
        pg.exec("UPDATE connector_items SET extra = id")
      end
      items_table.update!(columns_metadata: item_columns +
                                               [ { "name" => "extra", "type" => "integer", "nullable" => true } ])
      run_sync

      expect(IngestionBatch.order(:id).last.status).to eq("failed")
      expect(SyncJob.order(:id).last.status).to eq("failed")
      expect(analytics_rows).to eq(original_rows)
    end

    it "re-running an incremental sync with the same cursor is safe (case 7)" do
      items_table.update!(
        sync_strategy: "incremental",
        sync_configuration: { "cursor_column" => "updated_at" },
        primary_key_metadata: [ "id" ]
      )

      run_sync
      rows_after_first = analytics_rows

      run_sync

      expect(IngestionBatch.order(:id).last.status).to eq("succeeded")
      expect(IngestionBatch.order(:id).last.records_read).to eq(0)
      expect(analytics_rows).to eq(rows_after_first)
    end

    it "a duplicate sync job no-ops while one is already active (case 8)" do
      create(:sync_job, data_source: source, status: "running")

      expect { run_sync }.not_to change(SyncJob, :count)
      expect(IngestionBatch.count).to eq(0)
    end

    it "a partially failed import publishes only the valid rows and records the rejects (case 9)" do
      mutate_source do |pg|
        pg.exec("ALTER TABLE connector_items ALTER COLUMN amount DROP NOT NULL")
        pg.exec_params(
          "INSERT INTO connector_items (name, amount, updated_at) VALUES ($1, $2, $3)",
          [ "broken row", nil, Time.utc(2026, 1, 2) ]
        )
      end

      run_sync

      batch = IngestionBatch.order(:id).last
      expect(batch.status).to eq("succeeded")
      expect(batch.records_read).to eq(ConnectorTestDatabase::ITEM_COUNT + 1)
      expect(batch.records_written).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(batch.records_rejected).to eq(1)
      rows = analytics_rows
      expect(rows.size).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(rows.map { |row| row["amount"] }).to all(be_present)
    end
  end

  describe "case 10 — a query too costly is cancelled, never served" do
    let(:organization) { create(:organization) }
    let(:user) { create(:user) }
    let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

    before do
      create(:membership, organization:, user:, role: "analyst")
      create(:dimension, dataset: dataset, name: "name", field_name: "name", data_type: "string")
      create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
      dataset.update!(status: "active")
      materialize_fixture_table!
      # Load order (see the fragility note in spec/requests/security_spec.rb):
      # ExecutionError is defined inside executor.rb, so the constant must
      # exist before this file's rescue-based expectation runs.
      QueryEngine::Executor.name
    end

    after do
      fixture_connection.exec("DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}")
      fixture_connection.close
      @fixture_connection = nil
    end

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

    it "cancels a pathological query at the statement timeout and records the failure safely" do
      sleeper = QueryEngine::SqlBuilder::BuiltQuery.new(
        sql: "SELECT pg_sleep(10) AS sleeper", binds: [], dataset: dataset
      )

      expect do
        QueryEngine::Executor.execute(sleeper, organization: organization, user: user,
                                               authorizer: QueryEngine::PolicyAuthorizer.new(user),
                                               statement_timeout_ms: 500)
      end.to raise_error(QueryEngine::ExecutionError) do |error|
        expect(error.code).to eq(:query_timeout)
        expect(error.message).not_to include("pg_sleep")
      end

      execution = QueryExecution.order(:id).last
      expect(execution).to be_failed
      expect(execution.error_code).to eq("query_timeout")
      expect(execution.rows_returned).to eq(0)
    end
  end

  describe "case 13 — dashboard with a revoked report", type: :request do
    let(:organization) { create(:organization) }
    let(:viewer) { create(:user) }
    let(:dashboard) { create(:dashboard, :with_widgets, organization: organization, name: "Ops overview") }

    before do
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer
    end

    it "renders the placeholder for the revoked widget and keeps the rest readable" do
      revoked_widget = dashboard.dashboard_widgets.order(:position).first
      kept_report = dashboard.dashboard_widgets.order(:position).last.report

      revoked_widget.report.update!(status: "archived")

      get dashboard_path(dashboard)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Report no longer available")
      expect(response.body).to include(kept_report.name)
    end
  end

  describe "case 14 — a dataset change that breaks a report fails safe", type: :request do
    let(:organization) { create(:organization) }
    let(:analyst) { create(:user) }
    let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }
    let!(:report) { create(:report, :with_items_definition, organization: organization, dataset: dataset) }

    before do
      create(:membership, organization:, user: analyst, role: "analyst")
      sign_in analyst
      dataset.update!(status: "active")
      materialize_fixture_table!
    end

    after do
      fixture_connection.exec("DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}")
      fixture_connection.close
      @fixture_connection = nil
    end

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

    it "keeps the pinned version and refuses to run with stable, safe errors" do
      post run_report_path(report), as: :json
      expect(response).to have_http_status(:ok)
      pinned = report.reload.dataset_version

      dataset.metrics.find_by!(name: "total_revenue").update!(is_active: false)

      expect do
        post run_report_path(report), as: :json
      end.not_to change(QueryExecution, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      error = response.parsed_body["error"]
      expect(error["code"]).to eq("invalid_query")
      expect(error["details"].map { |detail| detail["code"] }).to include("unknown_field")
      expect(error.to_json).not_to include("SELECT")
      expect(report.reload.dataset_version).to eq(pinned)
    end
  end
end
