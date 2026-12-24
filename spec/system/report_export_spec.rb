require "rails_helper"

# R-08 — system spec for the export surface (Capybara, rack_test driver:
# the export is a plain form round trip, no JavaScript involved). Covers
# the observable states: the button for members who may run the report,
# its absence for a Viewer, and the queued notice for a large report (the
# download itself is asserted by the request specs).
RSpec.describe "Exporting a report as CSV", type: :system do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }
  let!(:report) { create(:report, :with_items_definition, organization: organization, dataset: dataset) }

  before do
    driven_by :rack_test
    create(:membership, organization: organization, user: analyst, role: "analyst")
    visit new_session_path
    fill_in "email_address", with: analyst.email_address
    fill_in "password", with: analyst.password
    click_on "Sign in"
  end

  after do
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    conn = PG.connect(dbname: config[:database], host: config[:host], user: config[:username])
    conn.exec("DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}")
    conn.close
  end

  it "offers the export to a member who may run the report" do
    visit report_path(report)

    expect(page).to have_button("Export CSV")
  end

  it "hides the export from a Viewer (the endpoint denies server-side too)" do
    viewer = create(:user)
    create(:membership, organization: organization, user: viewer, role: "viewer")

    visit new_session_path
    fill_in "email_address", with: viewer.email_address
    fill_in "password", with: viewer.password
    click_on "Sign in"

    visit report_path(report)

    expect(page).not_to have_button("Export CSV")
  end

  it "shows the queued notice for a large report instead of a download" do
    stub_const("Reports::ExportsController::MAX_INLINE_ROWS", 10)
    materialize_fixture_table!
    dataset.update!(status: "active")

    visit report_path(report)
    click_on "Export CSV"

    expect(page).to have_content("is being generated")
    expect(page).to have_button("Export CSV")
  ensure
    ExportReportJob::EXPORTS_DIR.glob("report-#{report.id}-user-*.csv*").each(&:delete)
  end

  # A real materialized analytics table on a dedicated connection (the
  # executor runs on its own connection, which cannot see the test
  # transaction's uncommitted DDL/DML); dropped again in the after hook.
  def materialize_fixture_table!
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    conn = PG.connect(dbname: config[:database], host: config[:host], user: config[:username])
    qualified = Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")
    conn.exec("CREATE SCHEMA IF NOT EXISTS analytics")
    conn.exec("DROP TABLE IF EXISTS #{qualified}")
    conn.exec(<<~SQL)
      CREATE TABLE #{qualified} (
        id integer PRIMARY KEY,
        name text NOT NULL,
        amount integer NOT NULL,
        active boolean NOT NULL,
        updated_at timestamp NOT NULL
      )
    SQL
    25.times do |i|
      conn.exec_params(
        "INSERT INTO #{qualified} VALUES ($1, $2, $3, $4, $5)",
        [ i + 1, "item #{i + 1}", (i + 1) * 10, i.even?, Time.utc(2026, 1, 1) + i * 3_600 ]
      )
    end
    conn.close
  end
end
