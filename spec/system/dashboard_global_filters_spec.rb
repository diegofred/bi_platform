require "rails_helper"

# R-07 — system spec for the global dashboard filters (Capybara,
# rack_test driver: the server-rendered round trips are the
# no-JavaScript path, and the filter controller is a progressive
# enhancement of the same form). Covers the observable outcomes: a mapped
# filter narrows only the mapped widgets while an unmapped widget is
# unaffected even when its dataset carries a same-named field (AC 1 and
# the plan §19.2 no-name-matching warning, AC 2), an invalid mapping is
# rejected at save with the stable error (AC 3), and the filter values
# travel through the engine's validated, parameterized filter path (AC 4).
RSpec.describe "Dashboard global filters", type: :system do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }

  # Two datasets whose reports expose a same-named dimension "name" over
  # the connector_items fixture columns — the §13.3 trap: equal names are
  # never assumed to be the same dimension. Memoizing methods (the spec
  # needs six fixtures; the RSpec memoized-helper budget is five).
  def sales_dataset
    @sales_dataset ||= begin
      dataset = create(:dataset, :with_items_schema, organization: organization, name: "Sales")
      dataset.update!(status: "active")
      dataset
    end
  end

  def ops_dataset
    @ops_dataset ||= begin
      dataset = create(:dataset, :with_items_schema, organization: organization, name: "Ops")
      dataset.update!(status: "active")
      dataset
    end
  end

  def sales_report
    @sales_report ||= create(:report, :with_items_definition, organization: organization,
                                                              dataset: sales_dataset,
                                                              name: "Sales by item",
                                                              visualization_type: "table")
  end

  def ops_report
    @ops_report ||= create(:report, :with_items_definition, organization: organization,
                                                            dataset: ops_dataset,
                                                            name: "Ops by item",
                                                            visualization_type: "table")
  end

  before do
    driven_by :rack_test
    create(:membership, organization: organization, user: analyst, role: "analyst")
    materialize_fixture_table!(sales_dataset, "item")
    materialize_fixture_table!(ops_dataset, "other")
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

  def materialize_fixture_table!(dataset, name_prefix)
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
        [ i + 1, "#{name_prefix} #{i + 1}", (i + 1) * 10, i.even?, Time.utc(2026, 1, 1) + i * 3_600 ]
      )
    end
  end

  def sign_in_as(user)
    visit new_session_path
    fill_in "email_address", with: user.email_address
    fill_in "password", with: user.password
    click_on "Sign in"
  end

  # A dashboard with one widget per dataset/report.
  def dashboard_with_widgets
    dashboard = create(:dashboard, organization: organization)
    create(:dashboard_widget, dashboard: dashboard, report: sales_report, position: 0)
    create(:dashboard_widget, dashboard: dashboard, report: ops_report, position: 1)
    dashboard
  end

  # AC 1 + AC 2 — the filter is mapped explicitly to the Sales widget
  # only; the Ops widget keeps rendering its own 25 rows even though its
  # dataset carries the same-named dimension "name".
  it "narrows only the mapped widget and never auto-maps the same-named field" do
    dashboard = dashboard_with_widgets
    sales_widget = dashboard.dashboard_widgets.order(:position).first
    dashboard.update!(filters_configuration: {
      "filters" => [ { "id" => "region", "label" => "Item name", "data_type" => "string",
                       "operator" => "equals", "mappings" => { sales_widget.id.to_s => "name" } } ]
    })

    visit dashboard_path(dashboard)
    expect(page).to have_selector(".report-results td", text: "other 25")

    fill_in "filters[region]", with: "item 1"
    click_on "Apply filters"

    within all(".dashboard-widget").first do
      expect(page).to have_selector("table.report-results td", text: "item 1")
      expect(page).not_to have_selector("table.report-results td", text: "item 2")
    end
    within all(".dashboard-widget").last do
      expect(page).to have_selector("table.report-results td", text: "other 1")
      expect(page).to have_selector("table.report-results td", text: "other 25")
    end
  end

  it "declares a filter through the builder and persists the explicit mapping" do
    dashboard = dashboard_with_widgets

    visit edit_dashboard_path(dashboard)
    click_on "Add filter"
    within ".filter-row" do
      fill_in "Filter label", with: "Item name"
      select "name (string)", from: "Widget: Sales by item"
    end
    click_on "Update Dashboard"

    expect(page).to have_content("Dashboard updated.")
    dashboard.reload
    filter = dashboard.filter_definitions.first
    expect(filter[:id]).to eq("filter_1")
    expect(filter[:label]).to eq("Item name")
    expect(filter[:mappings].keys).to eq([ dashboard.dashboard_widgets.first.id ])
    expect(filter[:mappings].values).to eq([ "name" ])

    # The read mode now offers the declared filter.
    visit dashboard_path(dashboard)
    expect(page).to have_field("filters[filter_1]")
  end

  it "rejects a type-incompatible mapping at save with the stable error (AC 3)" do
    dashboard = dashboard_with_widgets

    visit edit_dashboard_path(dashboard)
    click_on "Add filter"
    within ".filter-row" do
      select "number", from: "dashboard[filters][filter_1][data_type]"
      select "name (string)", from: "Widget: Sales by item"
    end
    click_on "Update Dashboard"

    expect(page).to have_content("which is incompatible with the filter's number type")
    # The rejected mapping is not saved; the empty declaration from the
    # add-filter round trip survives (it is valid on its own).
    expect(dashboard.reload.filter_definitions.first[:mappings]).to eq({})
  end

  it "removes a filter through the builder" do
    dashboard = dashboard_with_widgets
    sales_widget = dashboard.dashboard_widgets.order(:position).first
    dashboard.update!(filters_configuration: {
      "filters" => [ { "id" => "region", "label" => "Item name", "data_type" => "string",
                       "operator" => "equals", "mappings" => { sales_widget.id.to_s => "name" } } ]
    })

    visit edit_dashboard_path(dashboard)
    click_on "Remove filter"
    click_on "Update Dashboard"

    expect(page).to have_content("Dashboard updated.")
    expect(dashboard.reload.filter_definitions).to be_empty
  end

  # AC 4 — the submitted value is data, never code: it is bound as a
  # parameter by the engine's filter path, the widget renders its empty
  # state, and the analytics table survives.
  it "treats a hostile filter value as a parameter and leaves the source intact" do
    dashboard = dashboard_with_widgets
    sales_widget = dashboard.dashboard_widgets.order(:position).first
    dashboard.update!(filters_configuration: {
      "filters" => [ { "id" => "region", "label" => "Item name", "data_type" => "string",
                       "operator" => "equals", "mappings" => { sales_widget.id.to_s => "name" } } ]
    })

    visit dashboard_path(dashboard)
    fill_in "filters[region]", with: "item 1'; DROP TABLE analytics.ds#{sales_dataset.id}; --"
    click_on "Apply filters"

    within all(".dashboard-widget").first do
      expect(page).to have_content("The query returned no rows")
    end
    expect(fixture_connection.exec("SELECT 1 FROM analytics.ds#{sales_dataset.id} LIMIT 1")).not_to be_nil
  end
end
