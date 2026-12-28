require "rails_helper"

# R-01 — request specs for the report CRUD and run endpoint (plan §15):
# role-gated CRUD with tenant isolation, definition validation on save,
# and the run path executing the stored definition through the Q-06 engine
# path with the execution recorded under report_id. The run integration
# runs against the real local PostgreSQL with the same fixture shape the
# Q-06 endpoint specs use, so the endpoint is proven end to end.
RSpec.describe "Reports", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  before do
    create(:membership, organization: organization, user: analyst, role: "analyst")
    sign_in analyst
  end

  describe "GET /reports" do
    it "lists the organization's reports" do
      create(:report, organization: organization, dataset: dataset, name: "Quarterly sales")

      get reports_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Quarterly sales")
    end

    it "renders the empty state" do
      get reports_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No reports yet.")
    end

    it "returns JSON per §15" do
      create(:report, organization: organization, dataset: dataset, name: "Quarterly sales")

      get reports_path(format: :json)

      expect(response.parsed_body).to contain_exactly(a_hash_including("name" => "Quarterly sales"))
    end
  end

  describe "POST /reports" do
    let(:valid_params) do
      { report: { name: "Quarterly sales", dataset_id: dataset.id,
                  query_definition_json: { dataset: dataset.slug }.to_json } }
    end

    it "creates the report attributed to the creator" do
      expect { post reports_path, params: valid_params }.to change(Report, :count).by(1)

      report = Report.order(:id).last
      expect(report.created_by).to eq(analyst)
      expect(report.updated_by).to eq(analyst)
      expect(report.organization).to eq(organization)
      expect(report.query_definition).to eq({ "dataset" => dataset.slug })
      expect(response).to redirect_to(report_path(report))
    end

    it "rejects an invalid query definition (R-01 AC 2)" do
      post reports_path, params: { report: { name: "Bad", dataset_id: dataset.id,
                                             query_definition_json: { dataset: dataset.slug,
                                                                      metrics: [ "nope" ] }.to_json } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("nope")
      expect(Report.count).to eq(0)
    end

    it "rejects a report referencing another organization's dataset (R-01 AC 4)" do
      foreign_dataset = create(:dataset, :with_items_schema)

      expect do
        post reports_path, params: { report: { name: "Thief", dataset_id: foreign_dataset.id,
                                               query_definition_json: { dataset: foreign_dataset.slug }.to_json } }
      end.not_to change(Report, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("belongs to another organization")
    end

    it "denies a viewer (R-01 AC 1)" do
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      expect { post reports_path, params: valid_params }.not_to change(Report, :count)
      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "ignores a forged organization_id (tenant comes from Current)" do
      other_org = create(:organization)

      expect { post reports_path, params: valid_params.merge(organization_id: other_org.id) }
        .to change { Report.where(organization_id: organization.id).count }.by(1)
    end

    # R-04 — the visualization options travel with the report; the model
    # normalizes and validates them per type at save (AC 3).
    it "saves the visualization options with the report" do
      post reports_path, params: { report: valid_params[:report].merge(
        visualization_type: "bar",
        visualization_options: { title: "Sales by region", legend: "1",
                                 x_axis_title: "Region", y_axis_title: "Revenue" }
      ) }

      report = Report.order(:id).last
      expect(report.visualization_type).to eq("bar")
      expect(report.visualization_options).to eq(
        "title" => "Sales by region", "legend" => true,
        "x_axis_title" => "Region", "y_axis_title" => "Revenue"
      )
    end

    it "rejects an invalid option combination (R-04 AC 3)" do
      expect do
        post reports_path, params: { report: valid_params[:report].merge(
          visualization_type: "pie",
          visualization_options: { x_axis_title: "Region" }
        ) }
      end.not_to change(Report, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("unknown option")
    end
  end

  describe "GET /reports/:id" do
    it "shows the report with its definition and pinned version" do
      report = create(:report, organization: organization, dataset: dataset, name: "Quarterly sales")

      get report_path(report)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Quarterly sales")
      expect(response.body).to include(dataset.name)
      expect(response.body).to include("Query definition")
    end

    it "returns 404 for a report of another organization" do
      foreign = create(:report)

      get report_path(foreign)

      expect(response).to have_http_status(:not_found)
    end

    it "returns JSON per §15" do
      report = create(:report, organization: organization, dataset: dataset, name: "Quarterly sales")

      get report_path(report, format: :json)

      expect(response.parsed_body).to include("name" => "Quarterly sales",
                                              "query_definition" => { "dataset" => dataset.slug })
    end
  end

  describe "PATCH /reports/:id" do
    let!(:report) { create(:report, organization: organization, dataset: dataset) }
    let(:editor) { create(:user) }

    before do
      create(:membership, organization: organization, user: editor, role: "analyst")
      sign_in editor
    end

    it "updates the report and bumps updated_by (R-02 AC 4 groundwork)" do
      patch report_path(report), params: { report: { name: "Renamed report" } }

      expect(report.reload.name).to eq("Renamed report")
      expect(report.updated_by).to eq(editor)
      expect(response).to redirect_to(report_path(report))
    end

    it "re-validates the definition on update" do
      patch report_path(report),
            params: { report: { query_definition_json: { dataset: dataset.slug, metrics: [ "nope" ] }.to_json } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(report.reload.query_definition).to eq({ "dataset" => dataset.slug })
    end

    it "denies a viewer" do
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      patch report_path(report), params: { report: { name: "Hijacked" } }

      expect(report.reload.name).not_to eq("Hijacked")
      expect(response).to redirect_to(root_path)
    end
  end

  describe "DELETE /reports/:id" do
    it "deletes the report" do
      report = create(:report, organization: organization, dataset: dataset)

      expect { delete report_path(report) }.to change(Report, :count).by(-1)
      expect(response).to redirect_to(reports_path)
    end

    it "denies a viewer" do
      report = create(:report, organization: organization, dataset: dataset)
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      expect { delete report_path(report) }.not_to change(Report, :count)
      expect(response).to redirect_to(root_path)
    end
  end

  describe "POST /reports/:id/run (R-01 AC 3)" do
    let(:analyst_report) do
      create(:report, :with_items_definition, organization: organization, dataset: dataset)
    end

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
    # dedicated connection: the executor runs on its own connection, which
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

    it "executes the stored definition and returns the normalized results" do
      post run_report_path(analyst_report), as: :json

      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body["report_id"]).to eq(analyst_report.id)
      expect(body["row_count"]).to eq(25)
      expect(body["rows"].first).to eq([ "item 1", 10 ])
      expect(body["query_execution_id"]).to be_present
    end

    it "records the execution with report_id" do
      expect { post run_report_path(analyst_report), as: :json }
        .to change(QueryExecution, :count).by(1)

      execution = QueryExecution.order(:id).last
      expect(execution.report).to eq(analyst_report)
      expect(execution.user).to eq(analyst)
      expect(execution.status).to eq("succeeded")
    end

    it "renders the results table in HTML" do
      post run_report_path(analyst_report)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("25 rows")
      expect(response.body).to include("item 1")
    end

    it "replaces the results surface in place for a Turbo Stream submission" do
      # application-ui-experience: the run form is marked data-turbo-stream;
      # the response must be a stream (Turbo rejects non-redirect form
      # responses), targeting the results surface and confirming with a toast.
      post run_report_path(analyst_report), headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      expect(response.body).to include('target="report-results"')
      expect(response.body).to include("25 rows")
      expect(response.body).to include("Report ran")
    end

    it "renders the defined empty state when the query returns no rows" do
      analyst_report.update!(
        query_definition: {
          "dataset" => dataset.slug, "dimensions" => [ "name" ], "metrics" => [ "total_revenue" ],
          "filters" => [ { "field" => "name", "operator" => "equals", "value" => "missing item" } ]
        }
      )

      post run_report_path(analyst_report)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("The query returned no rows.")
    end

    it "answers a safe error when the stored definition no longer validates" do
      # The report is created while the definition is still valid; the
      # metric is deactivated afterwards, so the run-time re-validation
      # refuses the stored definition.
      report = analyst_report
      dataset.metrics.first.update!(is_active: false)

      post run_report_path(report), as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]["code"]).to eq("invalid_query")
      expect(response.parsed_body["error"].to_json).not_to include("SELECT")
    end

    it "refuses a stale dataset with 409 and a safe message" do
      dataset.update!(status: "stale")

      post run_report_path(analyst_report), as: :json

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error"]["code"]).to eq("dataset_stale")
      expect(response.parsed_body["error"]["message"]).not_to include("analytics.ds")
    end

    it "denies a viewer (the run executes a dataset query)" do
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      expect { post run_report_path(analyst_report), as: :json }.not_to change(QueryExecution, :count)

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]["code"]).to eq("forbidden")
    end

    it "returns 404 for a report of another organization" do
      foreign_report = create(:report, :with_items_definition)

      post run_report_path(foreign_report), as: :json

      expect(response).to have_http_status(:not_found)
      expect(QueryExecution.where(report: foreign_report).count).to eq(0)
    end
  end
end
