require "rails_helper"

# H-04 — Consolidated adversarial security suite (plan §19.2), HTTP level.
#
# This file executes the critical cases that must be proven through the
# request boundary, end to end:
#
#   §19.2 cases 1–2 — cross-tenant access matrix: one organization's member
#     against every resource and member/nested endpoint of another. The
#     per-resource CRUD negatives live in the T-04 harness
#     (spec/requests/tenant_isolation_spec.rb); this matrix adds the
#     nested/member endpoints (test_connection, discovery, sync, upload,
#     preview, validate, query, run, export, duplicate, relationships,
#     dimensions, metrics) in one place.
#
#   §19.2 case 12 — SQL injection through every client-input surface
#     (filters, sort, field names, export, modeling forms) against a real
#     materialized analytics table.
#
#   Secret handling — credentials never surface in any response.
#
# The remaining §19.2 cases (3, 5–11, 13, 14) run end to end in
# spec/security/critical_cases_spec.rb; the full case-to-test map is in that
# file's header and in docs/evidence.md.
RSpec.describe "Security adversarial suite", type: :request do
  let(:org_a) { create(:organization) }
  let(:org_b) { create(:organization) }
  let(:analyst) { create(:user) }

  before do
    create(:membership, organization: org_a, user: analyst, role: "analyst")
    sign_in analyst
    # Pre-existing Zeitwerk fragility (documented since H-03): ExecutionError
    # is defined inside executor.rb, so a lazy-loaded process raises NameError
    # from the controllers' rescue clauses before the executor has been
    # loaded anywhere. Production eager-loads, where the deny behavior below
    # is the real one; loading the executor here keeps this suite's
    # assertions on that behavior instead of the load-order artifact.
    # Follow-up (Q-06 owner): move the class to its own file.
    QueryEngine::Executor.name
  end

  describe "cross-tenant access matrix (§19.2 cases 1–2)" do
    # The whole foreign resource tree is built up front; the examples reach
    # it through `foreign(:key)` so the matrix stays one scenario, not a
    # lattice of memoized helpers.
    before do
      @foreign = {}
      @foreign[:source] = create(:data_source, organization: org_b, name: "Foreign source")
      @foreign[:table] = create(:data_table, data_source: @foreign[:source], organization: org_b,
                                             table_name: "foreign_items")
      @foreign[:dataset] = create(:dataset, :with_items_schema, organization: org_b, name: "Foreign dataset")
      create(:dimension, dataset: @foreign[:dataset], name: "name", field_name: "name", data_type: "string")
      @foreign[:report] = create(:report, :with_items_definition, organization: org_b,
                                  dataset: @foreign[:dataset], name: "Foreign report")
      @foreign[:dashboard] = create(:dashboard, :with_widgets, organization: org_b, name: "Foreign dashboard")
    end

    def foreign(key)
      @foreign.fetch(key)
    end

    it "denies every data source endpoint, including the async operations" do
      get data_source_path(foreign(:source))
      expect(response).to have_http_status(:not_found)

      get data_source_path(foreign(:source), format: :json)
      expect(response).to have_http_status(:not_found)

      patch data_source_path(foreign(:source)), params: { data_source: { name: "Hijacked" } }
      expect(response).to have_http_status(:not_found)
      expect(foreign(:source).reload.name).to eq("Foreign source")

      expect do
        delete data_source_path(foreign(:source))
      end.not_to change(DataSource, :count)
      expect(response).to have_http_status(:not_found)

      expect do
        post test_connection_data_source_path(foreign(:source))
      end.not_to have_enqueued_job(TestDataSourceConnectionJob)
      expect(response).to have_http_status(:not_found)

      expect do
        post discover_schema_data_source_path(foreign(:source))
      end.not_to have_enqueued_job(DiscoverDataSourceSchemaJob)
      expect(response).to have_http_status(:not_found)
    end

    it "denies the table, sync and upload surfaces of a foreign source" do
      get data_source_data_tables_path(foreign(:source))
      expect(response).to have_http_status(:not_found)

      patch data_source_data_table_path(foreign(:source), foreign(:table)),
            params: { data_table: { selected_for_ingestion: "1" } }
      expect(response).to have_http_status(:not_found)
      expect(foreign(:table).reload).not_to be_selected_for_ingestion

      expect do
        post data_source_sync_path(foreign(:source))
      end.not_to change(SyncJob, :count)
      expect(response).to have_http_status(:not_found)

      get data_source_sync_jobs_path(foreign(:source))
      expect(response).to have_http_status(:not_found)

      upload = Rack::Test::UploadedFile.new(StringIO.new("a,b\n1,2\n"), "text/csv",
                                            original_filename: "sales.csv")
      expect do
        post data_source_upload_path(foreign(:source)), params: { file: upload }
      end.not_to have_enqueued_job(CsvUploadIngestionJob)
      expect(response).to have_http_status(:not_found)
    end

    it "denies every dataset endpoint, including query execution" do
      get dataset_path(foreign(:dataset))
      expect(response).to have_http_status(:not_found)

      patch dataset_path(foreign(:dataset)), params: { dataset: { name: "Hijacked" } }
      expect(response).to have_http_status(:not_found)
      expect(foreign(:dataset).reload.name).to eq("Foreign dataset")

      expect do
        delete dataset_path(foreign(:dataset))
      end.not_to change(Dataset, :count)
      expect(response).to have_http_status(:not_found)

      post preview_dataset_path(foreign(:dataset))
      expect(response).to have_http_status(:not_found)

      post validate_dataset_path(foreign(:dataset))
      expect(response).to have_http_status(:not_found)

      expect do
        post dataset_queries_path(foreign(:dataset)), params: { query: { "dataset" => foreign(:dataset).slug } },
                                                    as: :json
      end.not_to change(QueryExecution, :count)
      expect(response).to have_http_status(:not_found)
    end

    it "denies every semantic field and relationship endpoint of a foreign dataset" do
      expect do
        post dataset_dimensions_path(foreign(:dataset)),
             params: { dimension: { name: "Stolen", field_name: "name", data_type: "string" } }
      end.not_to change(Dimension, :count)
      expect(response).to have_http_status(:not_found)

      foreign_dimension = foreign(:dataset).dimensions.sole
      patch dataset_dimension_path(foreign(:dataset), foreign_dimension),
            params: { dimension: { name: "Hijacked" } }
      expect(response).to have_http_status(:not_found)
      expect(foreign_dimension.reload.name).not_to eq("Hijacked")

      delete dataset_dimension_path(foreign(:dataset), foreign_dimension)
      expect(response).to have_http_status(:not_found)
      expect(foreign(:dataset).dimensions.count).to eq(1)

      get dataset_dimensions_path(foreign(:dataset))
      expect(response).to have_http_status(:not_found)

      expect do
        post dataset_metrics_path(foreign(:dataset)),
             params: { metric: { name: "Stolen", field_name: "amount", aggregation: "SUM" } }
      end.not_to change(Metric, :count)
      expect(response).to have_http_status(:not_found)

      expect do
        post dataset_dataset_relationships_path(foreign(:dataset)),
             params: { dataset_relationship: { relationship_type: "foreign_key", cardinality: "many_to_one",
                                               source_key: "id", target_key: "id" } }
      end.not_to change(DatasetRelationship, :count)
      expect(response).to have_http_status(:not_found)
    end

    it "denies every report endpoint, including run and export" do
      get report_path(foreign(:report))
      expect(response).to have_http_status(:not_found)

      patch report_path(foreign(:report)), params: { report: { name: "Hijacked" } }
      expect(response).to have_http_status(:not_found)
      expect(foreign(:report).reload.name).to eq("Foreign report")

      expect do
        delete report_path(foreign(:report))
      end.not_to change(Report, :count)
      expect(response).to have_http_status(:not_found)

      expect do
        post run_report_path(foreign(:report))
      end.not_to change(QueryExecution, :count)
      expect(response).to have_http_status(:not_found)

      expect do
        post export_report_path(foreign(:report))
      end.not_to have_enqueued_job(ExportReportJob)
      expect(response).to have_http_status(:not_found)
    end

    it "denies every dashboard endpoint, including duplicate" do
      get dashboard_path(foreign(:dashboard))
      expect(response).to have_http_status(:not_found)

      patch dashboard_path(foreign(:dashboard)), params: { dashboard: { name: "Hijacked" } }
      expect(response).to have_http_status(:not_found)
      expect(foreign(:dashboard).reload.name).to eq("Foreign dashboard")

      expect do
        delete dashboard_path(foreign(:dashboard))
      end.not_to change(Dashboard, :count)
      expect(response).to have_http_status(:not_found)

      expect do
        post duplicate_dashboard_path(foreign(:dashboard))
      end.not_to change(Dashboard, :count)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "SQL injection through every client-input surface (§19.2 case 12)" do
    let(:organization) { org_a }
    let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

    before do
      create(:dimension, dataset: dataset, name: "name", field_name: "name", data_type: "string")
      create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
      dataset.update!(status: "active")
      materialize_fixture_table!
    end

    after do
      fixture_connection.exec("DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}")
      fixture_connection.close
      @fixture_connection = nil
    end

    # A real materialized analytics table (S-04 shape) committed on a
    # dedicated connection, the same fixture the Q-06/R-01 specs use; the
    # executor runs on its own connection and cannot see the test
    # transaction's DDL/DML.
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

    def analytics_table_intact?
      fixture_connection.exec(
        "SELECT count(*) FROM #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}"
      ).first["count"].to_i
    end

    def run_query(payload)
      post dataset_queries_path(dataset), params: { query: payload }, as: :json
    end

    def default_payload
      { "dataset" => dataset.slug, "dimensions" => [ "name" ], "metrics" => [ "total_revenue" ] }
    end

    def hostile
      "x'; DROP TABLE #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}; --"
    end

    it "keeps a hostile filter value a bound parameter through the query endpoint" do
      run_query(default_payload.merge(
        "filters" => [ { "field" => "name", "operator" => "equals", "value" => hostile } ]
      ))

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["row_count"]).to eq(0)
      expect(analytics_table_intact?).to eq(25)
    end

    it "keeps a hostile contains pattern a bound parameter through the query endpoint" do
      run_query(default_payload.merge(
        "filters" => [ { "field" => "name", "operator" => "contains", "value" => "%'; DROP#{hostile}" } ]
      ))

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["row_count"]).to eq(0)
      expect(analytics_table_intact?).to eq(25)
    end

    it "keeps a hostile in-list element a bound parameter through the query endpoint" do
      run_query(default_payload.merge(
        "filters" => [ { "field" => "name", "operator" => "in", "value" => [ "item 1", hostile ] } ]
      ))

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["row_count"]).to eq(1)
      expect(analytics_table_intact?).to eq(25)
    end

    it "rejects a hostile sort field as an unknown field without executing anything" do
      expect do
        run_query(default_payload.merge("sort" => [ { "field" => hostile, "direction" => "asc" } ]))
      end.not_to change(QueryExecution, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]["details"]).to include(a_hash_including("code" => "unknown_field"))
      expect(analytics_table_intact?).to eq(25)
    end

    it "rejects a hostile sort direction without executing anything" do
      expect do
        run_query(default_payload.merge("sort" => [ { "field" => "name", "direction" => "asc; DROP TABLE x" } ]))
      end.not_to change(QueryExecution, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]["details"]).to include(a_hash_including("code" => "invalid_sort_direction"))
    end

    it "rejects hostile dimension and metric names as unknown fields" do
      expect do
        run_query(default_payload.merge("dimensions" => [ hostile ]))
      end.not_to change(QueryExecution, :count)
      expect(response.parsed_body["error"]["details"]).to include(a_hash_including("code" => "unknown_field"))

      expect do
        run_query(default_payload.merge("metrics" => [ "amount#{hostile}" ]))
      end.not_to change(QueryExecution, :count)
      expect(response.parsed_body["error"]["details"]).to include(a_hash_including("code" => "unknown_field"))

      expect(analytics_table_intact?).to eq(25)
    end

    it "rejects a hostile dataset slug without resolving anything" do
      expect do
        run_query(default_payload.merge("dataset" => "ds#{dataset.id}; DROP TABLE x"))
      end.not_to change(QueryExecution, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(analytics_table_intact?).to eq(25)
    end

    it "runs a stored report whose filter carries a hostile value as a bound parameter" do
      report = create(:report, :with_items_definition, organization: organization, dataset: dataset)
      report.update!(
        query_definition: {
          "dataset" => dataset.slug, "dimensions" => [ "name" ], "metrics" => [ "total_revenue" ],
          "filters" => [ { "field" => "name", "operator" => "equals", "value" => hostile } ]
        }
      )

      expect do
        post run_report_path(report), as: :json
      end.to change(QueryExecution, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["row_count"]).to eq(0)
      expect(analytics_table_intact?).to eq(25)
    end

    it "neutralizes hostile cell values in the CSV export" do
      report = create(:report, :with_items_definition, organization: organization, dataset: dataset)
      fixture_connection.exec("UPDATE #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")} " \
                               "SET name = '=cmd()' WHERE id = 1")

      post export_report_path(report)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("'=cmd()")
      expect(response.body).not_to start_with("=cmd()")
      expect(analytics_table_intact?).to eq(25)
    end

    it "rejects hostile identifiers and expressions on the modeling forms" do
      expect do
        post dataset_dimensions_path(dataset),
             params: { dimension: { name: "Evil", field_name: "name; DROP TABLE x", data_type: "string" } },
             as: :json
      end.not_to change(Dimension, :count)
      expect(response).to have_http_status(:unprocessable_entity)

      expect do
        post dataset_metrics_path(dataset),
             params: { metric: { name: "Evil", expression: "amount); DROP TABLE x; --" } },
             as: :json
      end.not_to change(Metric, :count)
      expect(response).to have_http_status(:unprocessable_entity)

      expect do
        post datasets_path,
             params: { dataset: { name: "Evil", definition_json: { source_tables: [ "ds#{dataset.id}; DROP TABLE x" ] }.to_json } }
      end.not_to change(Dataset, :count)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("source_tables must be an array of table ids")
    end
  end

  describe "credentials never surface in any response (§19.2 case 3, response half)" do
    let(:admin) { analyst }

    before do
      # An analyst cannot manage sources; promote the actor for this group —
      # the secret-handling contract is about responses, not roles.
      analyst.memberships.find_by(organization: org_a).update!(role: "admin")
    end

    it "hides the stored secret from the index, show and edit responses" do
      source = create(:data_source, organization: org_a, name: "Secretive",
                                    credentials: { "username" => "bi_reader", "password" => "sup3r-secret-pw" })

      get data_sources_path
      expect(response.body).not_to include("sup3r-secret-pw")

      get data_source_path(source)
      expect(response.body).not_to include("sup3r-secret-pw")

      get data_source_path(source, format: :json)
      expect(response.parsed_body).not_to include("credentials")
      expect(response.body).not_to include("sup3r-secret-pw")

      get edit_data_source_path(source)
      expect(response.body).not_to include("sup3r-secret-pw")
    end

    it "keeps the secret out of the responses after a credential rotation" do
      source = create(:data_source, organization: org_a)

      patch data_source_path(source),
            params: { data_source: { credentials_json: { username: "bi_reader", password: "r0tated-pw" }.to_json } }

      expect(response).to redirect_to(data_source_path(source))
      follow_redirect!
      expect(response.body).not_to include("r0tated-pw")

      get data_sources_path(format: :json)
      expect(response.body).not_to include("r0tated-pw")
    end
  end
end
