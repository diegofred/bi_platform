require "rails_helper"

# R-08 — job specs for ExportReportJob: the background half of the CSV
# export. The organization and user are re-resolved server-side (T-02
# rule), the stored definition is re-validated, the Q-04 executor
# re-checks dataset authorization, the row cap is honored, hostile values
# are neutralized, and a failed generation never leaves a partial temp
# file. The integration runs against a real materialized analytics table.
RSpec.describe ExportReportJob, type: :job do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }
  let!(:report) { create(:report, :with_items_definition, organization: organization, dataset: dataset) }

  before do
    create(:membership, organization: organization, user: user, role: "analyst")
    dataset.update!(status: "active")
    materialize_fixture_table!
    ExportReportJob::EXPORTS_DIR.mkpath
  end

  after do
    fixture_connection.exec("DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}")
    fixture_connection.close
    @fixture_connection = nil
    ExportReportJob::EXPORTS_DIR.glob("report-#{report.id}-user-*.csv*").each(&:delete)
  end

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

  def export_path
    described_class.export_path(report.id, user.id)
  end

  def perform
    described_class.perform_now(organization.id, report.id, user.id)
  end

  it "writes the sanitized CSV of the report results to the temp path (AC 1)" do
    perform

    expect(export_path).to exist
    rows = export_path.read.split("\r\n")
    expect(rows.first).to eq("name,total_revenue")
    expect(rows.size).to eq(26)
    expect(rows).to include("item 1,10", "item 25,250")
  end

  it "honors the row cap (AC 3 size limit)" do
    stub_const("ExportReportJob::MAX_ROWS", 10)

    perform

    rows = export_path.read.split("\r\n")
    expect(rows.size).to eq(11)
  end

  it "neutralizes hostile cell values in the generated file (AC 2)" do
    materialize_fixture_table!([ "=cmd()", "+SUM(A1)", "-2+3", "@import", "normal value" ])

    perform

    rows = export_path.read.split("\r\n").drop(1)
    expect(rows).to contain_exactly(
      "'=cmd(),10", "'+SUM(A1),20", "'-2+3,30", "'@import,40", "normal value,50"
    )
  end

  it "no-ops for an unknown organization (T-02 rule)" do
    expect { described_class.perform_now(report.id + 10_000, report.id, user.id) }.not_to raise_error
    expect(export_path).not_to exist
  end

  it "no-ops for an unknown report or user" do
    expect { described_class.perform_now(organization.id, report.id + 10_000, user.id) }.not_to raise_error
    expect { described_class.perform_now(organization.id, report.id, user.id + 10_000) }.not_to raise_error
    expect(export_path).not_to exist
  end

  it "skips a stored definition that no longer validates" do
    dataset.metrics.first.update!(is_active: false)

    expect { perform }.not_to raise_error
    expect(export_path).not_to exist
  end

  it "refuses a user without dataset access (defense in depth behind the endpoint gate)" do
    viewer = create(:user)
    create(:membership, organization: organization, user: viewer, role: "viewer")

    expect { described_class.perform_now(organization.id, report.id, viewer.id) }.not_to raise_error
    expect(described_class.export_path(report.id, viewer.id)).not_to exist
  end

  it "leaves no partial file behind when the generation fails" do
    allow(Reports::CsvExport).to receive(:call).and_raise(RuntimeError, "boom")

    expect { perform }.to raise_error(RuntimeError, "boom")
    expect(export_path).not_to exist
    expect(ExportReportJob::EXPORTS_DIR.glob("*.partial")).to be_empty
  end

  it "records the export in the audit trail (H-01)" do
    expect { perform }.to change(AuditEvent, :count).by(1)

    event = AuditEvent.order(:id).last
    expect(event).to have_attributes(
      organization: organization, user: user, action: "report.exported",
      resource_type: "Report", resource_id: report.id
    )
    expect(event.metadata).to include("row_count" => 25, "source" => "background")
  end
end
