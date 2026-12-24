require "rails_helper"

# Q-06 — request specs for the dataset-scoped query endpoint (plan §15):
# authorization per role and tenant, stable error codes with safe messages,
# the 413 payload bound and the rate-limit hook. Execution runs against the
# real local PostgreSQL with the same fixture shape the Q-04 executor specs
# use, so the endpoint is proven end to end, not stubbed.
RSpec.describe "Dataset queries", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  before do
    create(:membership, organization: organization, user: analyst, role: "analyst")
    create(:dimension, dataset: dataset, name: "name", field_name: "name", data_type: "string")
    create(:dimension, dataset: dataset, name: "updated_at", field_name: "updated_at", data_type: "datetime")
    create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
    dataset.update!(status: "active")
    materialize_fixture_table!
    sign_in analyst
  end

  after do
    fixture_connection.exec("DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}")
    fixture_connection.close
    @fixture_connection = nil
  end

  # A real materialized analytics table (S-04 shape) committed on a dedicated
  # connection: the executor runs on its own connection, which cannot see the
  # test transaction's uncommitted DDL/DML.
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

  def run_query(payload = default_payload, dataset_record: dataset)
    post dataset_queries_path(dataset_record), params: { query: payload }, as: :json
  end

  def default_payload
    { "dataset" => dataset.slug, "dimensions" => [ "name" ], "metrics" => [ "total_revenue" ],
      "sort" => [ { "field" => "name", "direction" => "asc" } ] }
  end

  describe "POST /datasets/:dataset_id/queries (AC 1)" do
    it "returns the normalized results JSON for a valid definition" do
      run_query

      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body["columns"]).to eq([ { "name" => "name", "type" => "string" },
                                      { "name" => "total_revenue", "type" => "integer" } ])
      expect(body["row_count"]).to eq(25)
      expect(body["rows"].first).to eq([ "item 1", 10 ])
      expect(body["truncated"]).to be(false)
      expect(body["duration_ms"]).to be_an(Integer)
      expect(body["query_execution_id"]).to be_present
    end

    it "records the execution with the requesting user and no report" do
      expect { run_query }.to change(QueryExecution, :count).by(1)

      execution = QueryExecution.order(:id).last
      expect(execution.user).to eq(analyst)
      expect(execution.dataset).to eq(dataset)
      expect(execution.report_id).to be_nil
      expect(execution.status).to eq("succeeded")
    end

    it "serves a repeated identical query from the cache (Q-05 contract)" do
      run_query
      first_id = response.parsed_body["query_execution_id"]
      run_query

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["cache_hit"]).to be(true)
      expect(response.parsed_body["query_execution_id"]).not_to eq(first_id)
    end
  end

  describe "invalid definitions (AC 1: stable error code + safe message)" do
    it "rejects an unknown field with the validator's stable code and creates no execution" do
      expect { run_query(default_payload.merge("metrics" => [ "nope" ])) }
        .not_to change(QueryExecution, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      error = response.parsed_body["error"]
      expect(error["code"]).to eq("invalid_query")
      expect(error["details"]).to include(a_hash_including("code" => "unknown_field"))
      expect(error.to_json).not_to include("SELECT")
    end

    it "rejects a non-allowlisted operator" do
      payload = default_payload.merge("filters" => [ { "field" => "name", "operator" => "MATCHES", "value" => "x" } ])

      run_query(payload)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]["details"]).to include(a_hash_including("code" => "unsupported_operator"))
    end

    it "rejects a malformed payload shape" do
      run_query({ "dataset" => 42 })

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]["details"]).to include(a_hash_including("code" => "invalid_dataset"))
    end

    it "rejects a definition targeting another dataset slug (dataset-scoped contract)" do
      other = create(:dataset, :with_items_schema, organization: organization)
      # Same semantic fields, so the definition is valid against both
      # datasets and only the slug differs.
      create(:dimension, dataset: other, name: "name", field_name: "name", data_type: "string")
      create(:metric, dataset: other, name: "total_revenue", field_name: "amount", aggregation: "SUM")

      run_query(default_payload.merge("dataset" => other.slug))

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]["code"]).to eq("dataset_mismatch")
      expect(QueryExecution.where(dataset: other).count).to eq(0)
    end

    it "answers 400 with a stable code when no query definition is sent" do
      post dataset_queries_path(dataset), as: :json

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]["code"]).to eq("missing_query")
    end
  end

  describe "payload limit (AC 3)" do
    it "answers 413 for an oversized payload without executing anything" do
      oversized = default_payload.merge("dimensions" => [ "name" ], "filler" => "x" * 70_000)

      expect { run_query(oversized) }.not_to change(QueryExecution, :count)

      expect(response).to have_http_status(:payload_too_large)
      expect(response.parsed_body["error"]["code"]).to eq("payload_too_large")
    end
  end

  describe "authorization per role and tenant (AC 2)" do
    it "denies a Viewer with 403 and a stable code" do
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")

      sign_in viewer
      run_query

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("forbidden")
    end

    it "returns 404 for another organization's dataset (tenant-scoped lookup)" do
      foreign_org = create(:organization)
      foreign_dataset = create(:dataset, :with_items_schema, organization: foreign_org)

      run_query(default_payload, dataset_record: foreign_dataset)

      expect(response).to have_http_status(:not_found)
      expect(QueryExecution.where(dataset: foreign_dataset).count).to eq(0)
    end

    it "never resolves a same-named dataset of another organization (§19.2 case 1)" do
      foreign_org = create(:organization)
      create(:dataset, :with_items_schema, organization: foreign_org, name: dataset.name, slug: dataset.slug)

      run_query

      # The definition's slug resolves inside the caller's organization only,
      # so the query runs against the caller's own dataset.
      expect(response).to have_http_status(:ok)
      execution = QueryExecution.order(:id).last
      expect(execution.dataset.organization_id).to eq(organization.id)
    end
  end

  describe "execution state errors (AC 1: safe messages)" do
    it "refuses a stale dataset with 409 and a stable code" do
      dataset.update!(status: "stale")

      run_query

      expect(response).to have_http_status(:conflict)
      error = response.parsed_body["error"]
      expect(error["code"]).to eq("dataset_stale")
      expect(error["message"]).not_to include("analytics.ds")
    end

    it "refuses a dataset without a materialized table with 409" do
      fixture_connection.exec("DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}")

      run_query

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error"]["code"]).to eq("dataset_not_materialized")
    end
  end

  describe "rate-limit hook (AC 4)" do
    # The hook counts in Rails.cache (the null store in the test environment
    # never counts), so the throttle is proven against a real memory store.
    around do |example|
      original_cache = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      begin
        example.run
      ensure
        Rails.cache = original_cache
      end
    end

    it "throttles the endpoint with 429 after the configured rate" do
      120.times do
        post dataset_queries_path(dataset), as: :json
        expect(response).to have_http_status(:bad_request)
      end

      post dataset_queries_path(dataset), as: :json

      expect(response).to have_http_status(:too_many_requests)
      expect(response.parsed_body["error"]["code"]).to eq("rate_limited")
    end
  end
end
