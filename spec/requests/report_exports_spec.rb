require "rails_helper"

# R-08 — request specs for the CSV export endpoint (plan §15
# POST /reports/:id/export): the download matches the report results within
# the row limit, hostile cell values are neutralized, the surface is
# role-gated and tenant-isolated, and a result larger than the inline cap
# is handed to ExportReportJob (queued, then downloaded and cleaned).
# The integration runs against a real materialized analytics table, the
# same fixture shape the R-01 run specs use.
RSpec.describe "Report CSV export", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }
  let!(:report) { create(:report, :with_items_definition, organization: organization, dataset: dataset) }

  before do
    create(:membership, organization: organization, user: analyst, role: "analyst")
    sign_in analyst
    dataset.update!(status: "active")
    materialize_fixture_table!
  end

  after do
    fixture_connection.exec("DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}")
    fixture_connection.close
    @fixture_connection = nil
    ExportReportJob::EXPORTS_DIR.glob("report-#{report.id}-user-*.csv*").each(&:delete)
  end

  # A real materialized analytics table (S-04 shape) committed on a
  # dedicated connection: the executor runs on its own connection, which
  # cannot see the test transaction's uncommitted DDL/DML. `names` allows a
  # hostile fixture for the injection examples.
  def materialize_fixture_table!(names = Array.new(25) { |i| "item #{i + 1}" })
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
    names.each_with_index do |name, i|
      fixture_connection.exec_params(
        "INSERT INTO #{qualified} VALUES ($1, $2, $3, $4, $5)",
        [ i + 1, name, (i + 1) * 10, i.even?, Time.utc(2026, 1, 1) + i * 3_600 ]
      )
    end
  end

  def fixture_connection
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    @fixture_connection ||= PG.connect(dbname: config[:database], host: config[:host], user: config[:username])
  end

  def csv_rows
    response.body.split("\r\n")
  end

  describe "POST /reports/:id/export (AC 1)" do
    it "downloads a CSV matching the report results as an attachment" do
      post export_report_path(report)

      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Type"]).to start_with("text/csv")
      expect(response.headers["Content-Disposition"]).to include("attachment")
      expect(response.headers["Content-Disposition"]).to include(%("#{report.name.parameterize}-#{report.id}.csv"))
      expect(csv_rows.first).to eq("name,total_revenue")
      expect(csv_rows.size).to eq(26)
      expect(csv_rows).to include("item 1,10", "item 25,250")
    end

    it "honors the definition's row limit" do
      report.update!(query_definition: report.query_definition.merge("limit" => 10))

      post export_report_path(report)

      expect(csv_rows.size).to eq(11)
      expect(csv_rows.first).to eq("name,total_revenue")
    end

    it "exports the empty state as a header-only CSV" do
      report.update!(
        query_definition: {
          "dataset" => dataset.slug, "dimensions" => [ "name" ], "metrics" => [ "total_revenue" ],
          "filters" => [ { "field" => "name", "operator" => "equals", "value" => "missing item" } ]
        }
      )

      post export_report_path(report)

      expect(csv_rows).to eq([ "name,total_revenue" ])
    end
  end

  describe "formula-injection protection (AC 2)" do
    it "neutralizes hostile cell values with the apostrophe prefix" do
      materialize_fixture_table!([ "=cmd()", "+SUM(A1)", "-2+3", "@import", "\ttabbed", "\rcr", "normal value" ])

      post export_report_path(report)

      # Order-independent: the definition sorts by name and collation
      # ordering of punctuation varies; the sanitization is what matters.
      # The carriage-return value is quoted by the csv gem (it contains a
      # control character), the rest stay bare fields.
      expect(csv_rows.drop(1)).to contain_exactly(
        "'=cmd(),10", "'+SUM(A1),20", "'-2+3,30", "'@import,40",
        "'\ttabbed,50", "\"'\rcr\",60", "normal value,70"
      )
    end
  end

  describe "role gating and tenant isolation (AC 3)" do
    it "denies a viewer server-side" do
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      expect { post export_report_path(report) }.not_to change(QueryExecution, :count)
      expect(response).to redirect_to(root_path)
    end

    it "returns 404 for another organization's report" do
      other_report = create(:report, :with_items_definition)

      post export_report_path(other_report)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "large exports (AC 3)" do
    before { stub_const("Reports::ExportsController::MAX_INLINE_ROWS", 10) }

    it "enqueues ExportReportJob instead of generating in the request" do
      expect { post export_report_path(report) }
        .to have_enqueued_job(ExportReportJob).with(organization.id, report.id, analyst.id)

      expect(response).to redirect_to(report_path(report))
      expect(flash[:notice]).to include("is being generated")
      expect(response.body).not_to include("item 1")
    end

    it "streams and deletes the ready background file on the next export" do
      path = ExportReportJob.export_path(report.id, analyst.id)
      path.dirname.mkpath
      path.write("name,total_revenue\r\nqueued row,1\r\n")

      post export_report_path(report)

      expect(response).to have_http_status(:ok)
      expect(response.headers["Content-Disposition"]).to include("attachment")
      expect(response.body).to eq("name,total_revenue\r\nqueued row,1\r\n")
      expect(path).not_to exist
    end
  end

  describe "error behavior" do
    it "redirects with a safe alert when the stored definition no longer validates" do
      dataset.metrics.first.update!(is_active: false)

      post export_report_path(report)

      expect(response).to redirect_to(report_path(report))
      expect(flash[:alert]).to include("no longer valid")
      expect(flash[:alert]).not_to include("SELECT")
    end

    it "records the export in the audit trail (H-01)" do
      expect do
        post export_report_path(report)
      end.to change(AuditEvent, :count).by(1)

      event = AuditEvent.order(:id).last
      expect(event).to have_attributes(
        organization: organization, user: analyst, action: "report.exported",
        resource_type: "Report", resource_id: report.id
      )
      expect(event.metadata).to include("row_count" => 25, "source" => "inline")
    end
  end
end
