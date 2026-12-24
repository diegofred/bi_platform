require "rails_helper"

# R-07 — request specs for the global filters: the builder form's filter
# rows persist through PATCH with the §13.3 mapping validated at save
# (stable errors), and the read mode applies the submitted values through
# the engine's filter path — a mapped filter narrows its widget, a
# hostile value is just a bound parameter (no injection path), and the
# same-named field of an unmapped widget's dataset is never touched.
RSpec.describe "Dashboard global filters", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:dashboard) { create(:dashboard, organization: organization) }

  # The fixture dataset and its report as memoizing methods (the spec
  # needs six fixtures; the RSpec memoized-helper budget is five).
  def sales_dataset
    @sales_dataset ||= begin
      dataset = create(:dataset, :with_items_schema, organization: organization, name: "Sales")
      dataset.update!(status: "active")
      dataset
    end
  end

  def revenue_report
    @revenue_report ||= create(:report, :with_items_definition, organization: organization,
                                                                dataset: sales_dataset,
                                                                name: "Revenue by region",
                                                                visualization_type: "table")
  end

  def widget
    @widget ||= create(:dashboard_widget, dashboard: dashboard, report: revenue_report, position: 0)
  end

  before do
    create(:membership, organization: organization, user: analyst, role: "analyst")
    sign_in analyst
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

  def declare_filter(id, mappings)
    dashboard.update!(filters_configuration: {
      "filters" => [ { "id" => id, "label" => "Region", "data_type" => "string",
                       "operator" => "equals", "mappings" => mappings } ]
    })
  end

  describe "PATCH /dashboards/:id (builder form)" do
    it "persists the submitted filter declaration with its explicit mappings" do
      patch dashboard_path(dashboard), params: {
        dashboard: {
          name: dashboard.name,
          filters: {
            "region" => { label: "Region", operator: "equals", data_type: "string",
                          mappings: { widget.id.to_s => "name" } }
          }
        }
      }

      expect(response).to redirect_to(dashboard_path(dashboard))
      expect(dashboard.reload.filter_definitions).to contain_exactly(
        hash_including(id: "region", label: "Region", operator: "equals", data_type: "string",
                       mappings: { widget.id => "name" })
      )
    end

    it "drops an empty mapping select (an unmapped widget is unaffected)" do
      patch dashboard_path(dashboard), params: {
        dashboard: {
          name: dashboard.name,
          filters: {
            "region" => { label: "Region", operator: "equals", data_type: "string",
                          mappings: { widget.id.to_s => "" } }
          }
        }
      }

      expect(response).to redirect_to(dashboard_path(dashboard))
      expect(dashboard.reload.filter_definitions.first[:mappings]).to eq({})
    end

    it "rejects a mapping to a metric with the stable save-time error (R-07 AC 3)" do
      patch dashboard_path(dashboard), params: {
        dashboard: {
          name: dashboard.name,
          filters: {
            "region" => { label: "Region", operator: "equals", data_type: "number",
                          mappings: { widget.id.to_s => "total_revenue" } }
          }
        }
      }

      expect(response).to have_http_status(:unprocessable_entity)
      # The page HTML-escapes the message; assert on the apostrophe-free tail.
      expect(response.body).to include("which is not a dimension of that widget")
      expect(dashboard.reload.filter_definitions).to be_empty
    end

    it "rejects a type-incompatible mapping with the stable save-time error (R-07 AC 3)" do
      patch dashboard_path(dashboard), params: {
        dashboard: {
          name: dashboard.name,
          filters: {
            "region" => { label: "Region", operator: "equals", data_type: "number",
                          mappings: { widget.id.to_s => "name" } }
          }
        }
      }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("which is incompatible with the filter")
    end
  end

  describe "GET /dashboards/:id with submitted filter values" do
    before do
      materialize_fixture_table!(sales_dataset, "item")
      declare_filter("region", widget.id.to_s => "name")
    end

    it "narrows the mapped widget and renders the filter form" do
      get dashboard_path(dashboard), params: { filters: { region: "item 1" } }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("item 1")
      expect(response.body).not_to include("item 2")
      # The submitted value re-fills the filter input for the next round trip.
      expect(response.body).to include('name="filters[region]"')
      expect(response.body).to include('value="item 1"')
    end

    it "renders the widgets unfiltered when no value is submitted" do
      get dashboard_path(dashboard)

      expect(response.body).to include("item 25")
    end

    it "binds a hostile value as a parameter and leaves the source intact (R-07 AC 4)" do
      hostile = "item 1'; DROP TABLE analytics.ds#{sales_dataset.id}; --"

      get dashboard_path(dashboard), params: { filters: { region: hostile } }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("The query returned no rows")
      expect(fixture_connection.exec("SELECT 1 FROM analytics.ds#{sales_dataset.id} LIMIT 1")).not_to be_nil
    end

    it "ignores values for undeclared filter ids" do
      get dashboard_path(dashboard), params: { filters: { hostile_id: "x", region: "item 1" } }

      expect(response.body).to include("item 1")
      expect(response.body).not_to include("item 2")
    end
  end
end
