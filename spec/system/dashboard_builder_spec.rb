require "rails_helper"

# R-06 — system spec for the dashboard builder and the read mode (Capybara,
# rack_test driver: the builder's server-rendered round trips are the
# no-JavaScript path, and the dashboard_builder controller is a progressive
# enhancement of the same form). Covers the observable outcomes of the
# item: building a dashboard over two reports, moving and resizing the
# widgets with the layout persisting after reload (AC 1), the read mode
# rendering widgets for a Viewer with a revoked report hidden per policy
# (AC 2), and every widget query running through the engine's recorded,
# capped path (AC 3).
RSpec.describe "Dashboard builder and read mode", type: :system do
  let(:organization) { create(:organization) }
  let(:viewer) { create(:user) }

  # The §10.1 example dataset shape over the connector_items fixture
  # columns, materialized on a dedicated connection so the Q-04 executor
  # (own connection, outside the test transaction) can query it — same
  # approach as the report system specs.
  let!(:sales_dataset) do
    dataset = create(:dataset, :with_items_schema, organization: organization, name: "Sales")
    create(:dimension, dataset: dataset, name: "region", field_name: "name", data_type: "string")
    create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
    dataset.update!(status: "active")
    dataset
  end

  let!(:revenue_report) do
    create(:report, :with_items_definition, organization: organization, dataset: sales_dataset,
                                            name: "Revenue by region", visualization_type: "table")
  end
  let!(:kpi_report) do
    create(:report, organization: organization, dataset: sales_dataset, name: "Total revenue",
                    visualization_type: "kpi",
                    visualization_options: { "title" => "Total revenue", "format" => "number" },
                    query_definition: { "dataset" => sales_dataset.slug, "metrics" => [ "total_revenue" ] })
  end

  before do
    driven_by :rack_test
    analyst = create(:user)
    create(:membership, organization: organization, user: analyst, role: "analyst")
    create(:membership, organization: organization, user: viewer, role: "viewer")
    materialize_fixture_table!(sales_dataset)
    sign_in_as analyst
  end

  after do
    Dataset.all.find_each do |dataset|
      fixture_connection.exec("DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}")
    end
    fixture_connection.close
  end

  def fixture_connection
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    @fixture_connection ||= PG.connect(dbname: config[:database], host: config[:host], user: config[:username])
  end

  def materialize_fixture_table!(dataset)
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

  def sign_in_as(user)
    visit new_session_path
    fill_in "email_address", with: user.email_address
    fill_in "password", with: user.password
    click_on "Sign in"
  end

  # A dashboard whose widgets run against the materialized fixture dataset
  # (the :with_widgets trait's own reports are not materialized).
  def dashboard_with_widgets(visibility: "members")
    dashboard = create(:dashboard, organization: organization, visibility: visibility)
    create(:dashboard_widget, dashboard: dashboard, report: revenue_report, position: 0)
    create(:dashboard_widget, dashboard: dashboard, report: kpi_report, position: 1)
    dashboard
  end

  # AC 1 — build: create a dashboard, add two reports as widgets, move and
  # resize them; the layout persists after reload.
  it "builds a dashboard from two reports and persists the moved, resized layout" do
    visit dashboards_path
    click_on "New dashboard"
    fill_in "Name", with: "Sales overview"
    click_on "Create Dashboard"

    expect(page).to have_content("Sales overview")
    dashboard = Dashboard.order(:created_at).last

    visit edit_dashboard_path(dashboard)
    select "Revenue by region", from: "add_widget_report_id"
    click_button "Add widget"
    select "Total revenue", from: "add_widget_report_id"
    click_button "Add widget"

    # Two rows now; move the second (Total revenue) above the first.
    within all(".widget-row").last do
      click_button "Move up"
    end

    # Resize: the KPI widget becomes narrow, the table wide.
    rows = all(".widget-row")
    within(rows.first) { fill_in "Width", with: "4" }
    within(rows.last) { fill_in "Width", with: "8" }
    click_on "Update Dashboard"

    expect(page).to have_content("Dashboard updated.")
    dashboard.reload
    widgets = dashboard.dashboard_widgets.order(:position)
    expect(widgets.map { |widget| widget.report.name }).to eq([ "Total revenue", "Revenue by region" ])
    expect(widgets.map(&:width)).to eq([ 4, 8 ])
    # The derived §13.2 layout references the real widget records in
    # position order, row-packed without overlaps.
    expect(dashboard.layout["columns"]).to eq(12)
    expect(dashboard.layout["widgets"].map { |entry| entry["id"] }).to eq(widgets.map(&:id))
    expect(dashboard.layout["widgets"].map { |entry| entry["width"] }).to eq([ 4, 8 ])

    # Reload (the read mode): the arrangement persisted and both widgets
    # render their report's data through the engine.
    visit dashboard_path(dashboard)
    within all(".dashboard-widget").first do
      expect(page).to have_content("Total revenue")
      expect(page).to have_selector(".kpi-value", text: "3,250")
    end
    within all(".dashboard-widget").last do
      expect(page).to have_selector("table.report-results th", text: "name")
      expect(page).to have_selector("table.report-results td", text: "item 1")
    end
  end

  it "removes a widget through the builder and re-derives the layout" do
    dashboard = dashboard_with_widgets

    visit edit_dashboard_path(dashboard)
    first(".widget-row").check "Remove"
    click_on "Update Dashboard"

    expect(page).to have_content("Dashboard updated.")
    expect(dashboard.reload.dashboard_widgets.count).to eq(1)
    expect(dashboard.reload.layout["widgets"].size).to eq(1)
  end

  # AC 2 (positive) — the read mode renders the widgets for a Viewer: the
  # shared dashboard is the grant, each widget renders through its report's
  # query path.
  it "renders the widgets with their data for a viewer in read mode" do
    dashboard = dashboard_with_widgets

    sign_in_as viewer
    visit dashboard_path(dashboard)

    expect(page).to have_selector(".dashboard-widget", count: 2)
    expect(page).to have_selector(".report-results td", text: "item 1")
    expect(page).to have_selector(".kpi-value", text: "3,250")
    # No editing surface is offered in read mode.
    expect(page).not_to have_link("Edit")
  end

  # AC 2 (negative) — a widget whose report the Viewer may not see (revoked
  # = archived) is hidden behind the defined placeholder; the other widget
  # still renders.
  it "hides a widget whose report was revoked and keeps rendering the rest" do
    dashboard = dashboard_with_widgets
    dashboard.dashboard_widgets.order(:position).first.report.update!(status: "archived")

    sign_in_as viewer
    visit dashboard_path(dashboard)

    expect(page).to have_selector("[data-widget-placeholder]", text: "Report no longer available")
    within all(".dashboard-widget").last do
      expect(page).to have_selector(".kpi-value", text: "3,250")
    end
  end

  # AC 2 (negative) — a private dashboard is for managers only: the Viewer
  # is denied server-side (the policy application R-05 deferred to R-06).
  it "denies a viewer a private dashboard" do
    dashboard = dashboard_with_widgets(visibility: "private")

    sign_in_as viewer
    visit dashboard_path(dashboard)

    expect(page).not_to have_content(dashboard.name)
    # The request spec proves the server-side denial; the UI redirects.
  end

  it "still shows a private dashboard to an owner" do
    owner = create(:user)
    create(:membership, organization: organization, user: owner, role: "owner")
    dashboard = dashboard_with_widgets(visibility: "private")

    sign_in_as owner
    visit dashboard_path(dashboard)

    expect(page).to have_content(dashboard.name)
    expect(page).to have_selector(".dashboard-widget", count: 2)
  end

  # AC 3 — widget queries execute through the engine: every rendered widget
  # records one QueryExecution attributed to its report (the same recorded,
  # capped path the Q-04 executor enforces for every caller).
  it "runs each widget's query through the engine with the execution recorded" do
    dashboard = dashboard_with_widgets

    sign_in_as viewer
    visit dashboard_path(dashboard)

    expect(page).to have_selector(".report-results td", text: "item 1")
    executions = QueryExecution.where(report_id: dashboard.dashboard_widgets.pluck(:report_id))
    expect(executions.count).to eq(2)
    expect(executions.where(report: revenue_report).pluck(:rows_returned)).to eq([ 25 ])
    expect(executions.where(report: kpi_report).pluck(:rows_returned)).to eq([ 1 ])
  end

  it "renders a safe per-widget error when a widget's dataset is not materialized" do
    dashboard = dashboard_with_widgets

    # The analytics table is dropped behind the engine's back: the widget
    # shows its own safe error state and the dashboard still renders.
    qualified = Ingestion::SchemaManager.quoted_table_name("analytics.ds#{sales_dataset.id}")
    fixture_connection.exec("DROP TABLE IF EXISTS #{qualified}")

    sign_in_as viewer
    visit dashboard_path(dashboard)

    expect(page).to have_selector(".widget-error", text: /has not been materialized/)
    expect(page).to have_selector(".dashboard-widget", count: 2)
  end
end
