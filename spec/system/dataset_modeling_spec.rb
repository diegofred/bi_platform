require "rails_helper"

# S-05 — modeling UI system spec (Capybara, rack_test driver: plain form
# round-trips, no JavaScript involved). Covers the observable states of the
# guided builder and the modeling surface: create with source tables, add
# dimensions/metrics (valid and error cases), validate, preview, and the
# viewer's read-only view of the page.
RSpec.describe "Modeling a dataset", type: :system do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:source) { create(:data_source, organization: organization, name: "Warehouse") }

  before do
    driven_by :rack_test
    create(:data_table, data_source: source, table_name: "connector_items",
                        columns_metadata: [
                          { "name" => "id", "type" => "integer", "nullable" => false },
                          { "name" => "name", "type" => "text", "nullable" => false },
                          { "name" => "amount", "type" => "integer", "nullable" => false }
                        ])
    create(:membership, organization:, user: analyst, role: "analyst")
    visit new_session_path
    fill_in "email_address", with: analyst.email_address
    fill_in "password", with: analyst.password
    click_on "Sign in"
  end

  def quoted_table_for(dataset)
    Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")
  end

  # Stands in for a successful S-04 materialization so the preview panel has
  # content to show (the builder itself is covered by the S-04 specs).
  def stub_materialized_table!(dataset)
    Ingestion::SchemaManager.ensure_schemas!
    ActiveRecord::Base.connection.execute(
      "CREATE TABLE #{quoted_table_for(dataset)} (id integer, name text, amount integer, " \
      "active boolean, updated_at timestamp)"
    )
    ActiveRecord::Base.connection.execute(
      "INSERT INTO #{quoted_table_for(dataset)} (id, name, amount, active, updated_at) VALUES " \
      "(1, 'item 1', 10, true, '2026-01-01 00:00:00'), (2, 'item 2', 20, true, '2026-01-01 00:01:00')"
    )
  end

  after do
    Dataset.all.find_each do |dataset|
      ActiveRecord::Base.connection.execute("DROP TABLE IF EXISTS #{quoted_table_for(dataset)}")
    end
  end

  it "creates a dataset from selected tables and models dimensions and metrics" do
    visit new_dataset_path

    expect(page).to have_content("Source tables")
    fill_in "Name", with: "Sales"
    check "connector_items (Warehouse)"
    click_on "Create Dataset"

    expect(page).to have_content("Dataset \"Sales\" created.")
    expect(page).to have_content("connector_items")

    within "#dimensions" do
      fill_in "Name", with: "Product"
      select "name", from: "Field"
      select "string", from: "Data type"
      click_on "Add dimension"
    end
    expect(page).to have_content("Dimension added.")
    within "#dimensions" do
      expect(page).to have_content("Product")
      expect(page).to have_content("name")
    end

    # application-ui-experience: sections are Turbo Frames — switch to the
    # Metrics section before working in it.
    click_on "Metrics"
    within "#metrics" do
      fill_in "Name", with: "Total"
      select "amount", from: "Field"
      select "SUM", from: "Aggregation"
      click_on "Add metric"
    end
    expect(page).to have_content("Metric added.")
    within "#metrics" do
      expect(page).to have_content("SUM(amount)")
    end
  end

  it "renders a validation error safely when a metric is rejected" do
    dataset = create(:dataset, :with_items_schema, organization: organization, name: "Sales")
    visit dataset_path(dataset)

    click_on "Metrics"
    within "#metrics" do
      fill_in "Name", with: "Broken"
      fill_in "Expression (calculated metrics; leave field/aggregation empty)",
              with: "Revenue); DROP TABLE metrics; --"
      click_on "Add metric"
    end

    expect(page).to have_content("unsupported characters")
    expect(Metric.where(dataset_id: dataset.id)).to be_empty
  end

  it "validates the model and previews sample rows from the materialized table" do
    dataset = create(:dataset, :with_items_schema, organization: organization, name: "Sales")
    create(:dimension, dataset: dataset, name: "Product", field_name: "name", data_type: "string")
    create(:metric, dataset: dataset, name: "Total", field_name: "amount", aggregation: "SUM")
    stub_materialized_table!(dataset)

    visit dataset_path(dataset)

    click_on "Validation"
    within "#validation" do
      click_on "Validate"
    end
    expect(page).to have_content("The dataset model is valid")

    click_on "Preview"
    within "#preview" do
      click_on "Preview rows"
    end
    expect(page).to have_content("Sample rows")
    expect(page).to have_content("item 1")
    expect(page).to have_content("item 2")
  end

  it "reports an actionable message when the dataset has not been materialized" do
    dataset = create(:dataset, :with_items_schema, organization: organization, name: "Sales")
    visit dataset_path(dataset)

    click_on "Preview"
    within "#preview" do
      click_on "Preview rows"
    end

    expect(page).to have_content("the dataset has not been materialized yet")
  end

  it "keeps a viewer out of the modeling surface entirely (S-01 policy: no dataset surface)" do
    dataset = create(:dataset, :with_items_schema, organization: organization, name: "Sales")
    viewer = create(:user)
    create(:membership, organization:, user: viewer, role: "viewer")

    visit new_session_path
    fill_in "email_address", with: viewer.email_address
    fill_in "password", with: viewer.password
    click_on "Sign in"

    visit dataset_path(dataset)

    # The dataset page itself is denied server-side (DatasetPolicy show? is
    # Analyst+), so the viewer never reaches any modeling form: the visit
    # redirects back to the landing page.
    expect(page).to have_current_path(root_path)
  end
end
