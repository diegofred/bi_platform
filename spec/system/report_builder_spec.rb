require "rails_helper"

# R-02 — system spec for the visual report builder (Capybara, rack_test
# driver: the builder's server-rendered round trips are the no-JavaScript
# path, and the Stimulus controller is a progressive enhancement of the same
# form). Covers the observable outcomes of the item: building and saving a
# report over the §10.1 example dataset without SQL, preview results and
# safe actionable errors, per-dataset field offering (no cross-dataset
# selection), and the edit flow re-validating, re-running the preview and
# bumping updated_by.
RSpec.describe "Building a report", type: :system do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }

  # The §10.1 example dataset shape (plan §10.1), modeled over the
  # connector_items fixture columns so the preview can execute against a
  # real materialized analytics table.
  let!(:sales_dataset) do
    dataset = create(:dataset, :with_items_schema, organization: organization, name: "Sales")
    create(:dimension, dataset: dataset, name: "region", field_name: "name", data_type: "string")
    create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
    create(:metric, dataset: dataset, name: "transaction_count", field_name: "amount", aggregation: "COUNT")
    create(:metric, dataset: dataset, name: "average_order", field_name: "amount", aggregation: "AVG")
    dataset.update!(status: "active")
    dataset
  end

  before do
    driven_by :rack_test
    create(:membership, organization: organization, user: analyst, role: "analyst")
    visit new_session_path
    fill_in "email_address", with: analyst.email_address
    fill_in "password", with: analyst.password
    click_on "Sign in"
  end

  # The Q-04 executor runs on its own connection, which cannot see the test
  # transaction's uncommitted DDL/DML: the materialized table is created
  # committed on a dedicated connection (same approach as the R-01 run
  # specs).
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

  after do
    Dataset.all.find_each do |dataset|
      fixture_connection.exec("DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}")
    end
    fixture_connection.close
  end

  it "builds, previews and saves a report over the example dataset without SQL (AC 1)" do
    materialize_fixture_table!(sales_dataset)
    visit new_report_path

    expect(page).to have_content("Select a dataset to pick its dimensions and metrics.")

    select "Sales", from: "Dataset"
    click_button "Show fields"
    expect(page).to have_content("region")
    expect(page).to have_content("total_revenue")

    check "region"
    check "total_revenue"

    click_button "Add filter"
    select "region", from: "builder_filter_0_field"
    select "equals", from: "builder_filter_0_operator"
    fill_in "builder_filter_0_value", with: "item 3"

    click_button "Add sort"
    select "total_revenue", from: "builder_sort_0_field"
    select "desc", from: "builder_sort_0_direction"
    fill_in "report_builder_limit", with: "10"

    click_button "Preview"
    within "#builder-preview" do
      expect(page).to have_content("1 rows")
      expect(page).to have_content("item 3")
      expect(page).to have_content("30")
    end

    fill_in "Name", with: "Sales by region"
    click_button "Create Report"

    expect(page).to have_content("Report \"Sales by region\" created.")
    report = Report.order(:id).last
    expect(report.created_by).to eq(analyst)
    expect(report.dataset).to eq(sales_dataset)
    expect(report.query_definition).to eq(
      "dataset" => sales_dataset.slug,
      "dimensions" => [ "region" ],
      "metrics" => [ "total_revenue" ],
      "filters" => [ { "field" => "region", "operator" => "equals", "value" => "item 3" } ],
      "sort" => [ { "field" => "total_revenue", "direction" => "desc" } ],
      "limit" => 10
    )
  end

  it "renders preview validation errors as actionable messages without SQL internals (AC 2)" do
    visit new_report_path
    select "Sales", from: "Dataset"
    click_button "Show fields"
    check "total_revenue"

    click_button "Add filter"
    select "total_revenue", from: "builder_filter_0_field"
    select "equals", from: "builder_filter_0_operator"
    fill_in "builder_filter_0_value", with: "not-a-number"

    click_button "Preview"
    within "#builder-preview" do
      expect(page).to have_content("expects a number")
      expect(page).to have_no_content(/SELECT|FROM|WHERE/i)
    end
    expect(Report.count).to eq(0)
  end

  it "reports an actionable message when the dataset is not materialized" do
    visit new_report_path
    select "Sales", from: "Dataset"
    click_button "Show fields"
    check "region"
    check "total_revenue"
    click_button "Preview"

    within "#builder-preview" do
      expect(page).to have_content("the dataset has not been materialized yet")
    end
  end

  it "offers only the selected dataset's fields (AC 3)" do
    marketing_dataset = create(:dataset, :with_items_schema, organization: organization, name: "Marketing")
    create(:dimension, dataset: marketing_dataset, name: "channel", field_name: "name", data_type: "string")
    create(:metric, dataset: marketing_dataset, name: "clicks", field_name: "amount", aggregation: "SUM")

    visit new_report_path
    select "Marketing", from: "Dataset"
    click_button "Show fields"

    within "fieldset[data-report-builder-target='fieldPicker']" do
      expect(page).to have_content("channel")
      expect(page).to have_content("clicks")
      expect(page).to have_no_content("region")
      expect(page).to have_no_content("total_revenue")
    end

    check "channel"
    check "clicks"
    fill_in "Name", with: "Marketing channels"
    click_button "Create Report"

    expect(page).to have_content("Report \"Marketing channels\" created.")
    report = Report.order(:id).last
    expect(report.dataset).to eq(marketing_dataset)
    expect(report.query_definition["dataset"]).to eq(marketing_dataset.slug)
    expect(report.query_definition["dimensions"]).to eq([ "channel" ])
  end

  it "edits a report, re-runs the preview and bumps updated_by (AC 4)" do
    materialize_fixture_table!(sales_dataset)
    report = create(:report, organization: organization, dataset: sales_dataset, name: "Sales by region",
                             query_definition: { "dataset" => sales_dataset.slug,
                                                 "dimensions" => [ "region" ],
                                                 "metrics" => [ "total_revenue" ] })
    editor = create(:user)
    create(:membership, organization: organization, user: editor, role: "analyst")

    visit new_session_path
    fill_in "email_address", with: editor.email_address
    fill_in "password", with: editor.password
    click_on "Sign in"

    visit edit_report_path(report)
    expect(page).to have_checked_field("region")
    expect(page).to have_checked_field("total_revenue")

    check "transaction_count"
    click_button "Preview"
    within "#builder-preview" do
      expect(page).to have_content("25 rows")
    end

    click_button "Update Report"
    expect(page).to have_content("Report updated.")

    report.reload
    expect(report.updated_by).to eq(editor)
    expect(report.query_definition["metrics"]).to eq([ "total_revenue", "transaction_count" ])
  end

  it "re-validates on edit and keeps the stored definition when invalid (AC 4)" do
    report = create(:report, organization: organization, dataset: sales_dataset, name: "Sales by region",
                             query_definition: { "dataset" => sales_dataset.slug,
                                                 "dimensions" => [ "region" ],
                                                 "metrics" => [ "total_revenue" ] })

    visit edit_report_path(report)
    click_button "Add filter"
    select "total_revenue", from: "builder_filter_0_field"
    select "equals", from: "builder_filter_0_operator"
    fill_in "builder_filter_0_value", with: "not-a-number"
    click_button "Update Report"

    expect(page).to have_content("expects a number")
    report.reload
    expect(report.query_definition["filters"]).to be_nil
  end

  it "asks for a dataset before a preview can run" do
    visit new_report_path
    click_button "Preview"

    within "#builder-preview" do
      expect(page).to have_content("Select a dataset to preview.")
    end
  end

  it "shows the no-datasets empty state" do
    sales_dataset.destroy
    visit new_report_path

    expect(page).to have_content("No datasets available yet. Create a dataset first.")
  end

  it "keeps a viewer out of the builder (server-side denial)" do
    viewer = create(:user)
    create(:membership, organization: organization, user: viewer, role: "viewer")

    visit new_session_path
    fill_in "email_address", with: viewer.email_address
    fill_in "password", with: viewer.password
    click_on "Sign in"

    visit new_report_path

    expect(page).to have_current_path(root_path)
    expect(page).to have_no_field("report[name]")
  end
end
