require "rails_helper"

# H-07 — End-to-end acceptance: the plan §28 product flow as one automated
# system test (Capybara, rack_test driver: the flow is server-rendered form
# round trips; the ECharts layer is a progressive enhancement of the same
# data). The journey runs exactly as a user would drive it: register →
# create organization → register a PostgreSQL source → test connection →
# discover → select a table → sync → dataset → dimension + metric → report
# → dashboard → Viewer reads it → a foreign organization's user is denied.
#
# The source is the real local PostgreSQL fixture (ConnectorTestDatabase,
# owner decision in handoff §1.4: local services, no Docker) and the
# pipeline runs the real job chain through the Sidekiq-backed adapter
# (perform_enqueued_jobs executes the enqueued SyncDataSourceJob → ingest →
# normalize → publish and MaterializeDatasetJob chain).
#
# The example runs without transactional tests: the Q-04 executor queries
# on its own connection, which cannot see uncommitted test-transaction DDL,
# so the ingested and materialized analytics tables must be committed.
# cleanup_acceptance_data! removes everything the journey created (dynamic
# analytics tables first, then metadata in foreign-key-safe order).
RSpec.describe "MVP acceptance — the §28 product flow", type: :system do
  self.use_transactional_tests = false

  let(:viewer) { create(:user, email_address: "viewer@mvp-acceptance.test") }

  before do
    driven_by :rack_test
    # Idempotent: removes leftovers of an earlier failed run (a fixed
    # email address would otherwise collide at registration).
    cleanup_acceptance_data!
    ConnectorTestDatabase.reset
  end

  after { cleanup_acceptance_data! }

  it "runs the full product journey from organization creation to cross-tenant denial" do
    # §28 step 1 — a user registers and creates an organization.
    visit new_registration_path
    fill_in "user_email_address", with: "owner@mvp-acceptance.test"
    fill_in "user_password", with: "owner-password-1"
    fill_in "user_password_confirmation", with: "owner-password-1"
    click_on "Sign up"

    # User-onboarding: the fresh signup (no organization yet) is routed to
    # the organization-creation surface instead of the overview.
    expect(page).to have_content("Create an organization")
    fill_in "organization_name", with: "Acme Analytics"
    click_on "Create organization"
    # The landing page renders no flash; the created organization is the
    # observable outcome (and the creator is its Owner membership).
    organization = Organization.order(:id).last
    expect(organization.name).to eq("Acme Analytics")
    expect(organization.memberships.find_by(user: User.find_by(email_address: "owner@mvp-acceptance.test")))
      .to have_attributes(role: "owner", status: "active")
    expect(page).to have_content("Acme Analytics")

    # §28 step 2 — register a PostgreSQL connection (credentials are
    # write-only: the form and every later page render none of the secret).
    visit new_data_source_path
    fill_in "Name", with: "Sales DB"
    select "postgresql", from: "Adapter"
    fill_in "data_source_configuration_json",
            with: ConnectorTestDatabase.reader_configuration.to_json
    fill_in "data_source_credentials_json",
            with: ConnectorTestDatabase.reader_credentials.to_json
    click_on "Create Data source"

    expect(page).to have_content("Data source \"Sales DB\" created.")
    source = DataSource.order(:id).last
    expect(page).to have_no_content(ConnectorTestDatabase::PASSWORD)

    # §28 step 3 — test the connection; the outcome is recorded by the job
    # and shown on the source page (label/value pair in the shared UI).
    perform_enqueued_jobs { click_on "Test connection" }
    visit data_source_path(source)
    expect(page).to have_content("Test outcome")
    expect(page).to have_content("succeeded")

    # §28 step 4 — discover the available tables (table name + column count
    # as separate cells in the shared table treatment).
    perform_enqueued_jobs { click_on "Discover schema" }
    visit data_source_path(source)
    expect(page).to have_content("connector_items")
    expect(page).to have_content("4 columns")
    expect(page).to have_content("connector_lookup")
    expect(page).to have_content("2 columns")

    # §28 step 5 — select a table for ingestion.
    visit data_source_data_tables_path(source)
    items_row = all("tr").find { |row| row.has_content?("connector_items") }
    within(items_row) do
      check "Selected"
      click_on "Save"
    end
    expect(page).to have_content("Table \"connector_items\" updated.")

    # §28 step 6 — run a sync; the history reflects the completed run.
    visit data_source_path(source)
    perform_enqueued_jobs { click_on "Sync now (selected tables)" }
    expect(page).to have_content("Sync started for \"Sales DB\"")
    expect(page).to have_content("Succeeded")
    expect(page).to have_content("connector_items")

    # §28 step 7 — create a dataset over the imported data; saving
    # materializes it (S-04 recorded default), so the engine can query it.
    perform_enqueued_jobs do
      visit new_dataset_path
      fill_in "Name", with: "Sales"
      check "connector_items (Sales DB)"
      click_on "Create Dataset"
    end
    expect(page).to have_content("Dataset \"Sales\" created.")
    expect(Dataset.order(:id).last.reload.status).to eq("active")

    # §28 step 8 — define a dimension and a metric.
    within "#dimensions" do
      fill_in "Name", with: "Region"
      select "name", from: "Field"
      select "string", from: "Data type"
      click_on "Add dimension"
    end
    expect(page).to have_content("Dimension added.")

    click_on "Metrics"
    within "#metrics" do
      fill_in "Name", with: "Total revenue"
      select "amount", from: "Field"
      select "SUM", from: "Aggregation"
      click_on "Add metric"
    end
    expect(page).to have_content("Metric added.")

    # §28 steps 9–10 — build a table report without SQL and save it.
    visit new_report_path
    select "Sales", from: "Dataset"
    click_button "Show fields"
    check "Region"
    check "Total revenue"
    click_button "Preview"
    within "#builder-preview" do
      expect(page).to have_content("25 rows")
      expect(page).to have_content("item 1")
      expect(page).to have_content("10")
    end

    fill_in "Name", with: "Items revenue"
    click_button "Create Report"
    expect(page).to have_content("Report \"Items revenue\" created.")
    report = Report.order(:id).last

    # §28 step 11 — add the report to a dashboard.
    visit dashboards_path
    click_on "New dashboard"
    fill_in "Name", with: "Sales overview"
    click_on "Create Dashboard"
    dashboard = Dashboard.order(:id).last

    visit edit_dashboard_path(dashboard)
    select "Items revenue", from: "add_widget_report_id"
    click_button "Add widget"
    click_on "Update Dashboard"
    expect(page).to have_content("Dashboard updated.")

    visit dashboard_path(dashboard)
    expect(page).to have_selector("table.report-results td", text: "item 1")

    # The Viewer joins the organization before the read step (plan §28 step
    # 12 presumes an existing same-organization Viewer; invitation is not one
    # of the §28 steps). See the evidence entry: the Members UI form is
    # broken (T-03 defect, repro recorded there) — the membership is created
    # directly here, which is the same server-side outcome.
    create(:membership, organization: organization, user: viewer, role: "viewer")

    # §28 step 12 — a Viewer of the same organization opens the dashboard
    # and sees the widget's data, with no editing surface.
    visit root_path
    click_on "Sign out"
    visit new_session_path
    fill_in "email_address", with: viewer.email_address
    fill_in "password", with: viewer.password
    click_on "Sign in"

    visit dashboard_path(dashboard)
    expect(page).to have_content("Sales overview")
    expect(page).to have_selector("table.report-results td", text: "item 1")
    expect(page).not_to have_link("Edit")

    # §28 step 13 — a user of another organization is denied the resource
    # (tenant-scoped lookup: 404, never the record).
    foreign_organization = create(:organization)
    foreign_user = create(:user, email_address: "foreign@mvp-acceptance.test")
    create(:membership, organization: foreign_organization, user: foreign_user, role: "owner")

    visit root_path
    click_on "Sign out"
    visit new_session_path
    fill_in "email_address", with: foreign_user.email_address
    fill_in "password", with: foreign_user.password
    click_on "Sign in"

    visit dashboard_path(dashboard)
    # Tenant-scoped lookup: another organization's resource is 404 (the
    # local test env renders Rails' debug body for it — which quotes the
    # spec's own source, so body-text assertions would be meaningless here;
    # the status is what the route contract fixes).
    expect(page.status_code).to eq(404)

    visit report_path(report)
    expect(page.status_code).to eq(404)
  end

  private

    # The fixed email addresses the journey registers; the cleanup removes
    # exactly these users (and what hangs off them).
    def acceptance_emails
      %w[
        owner@mvp-acceptance.test
        viewer@mvp-acceptance.test
        foreign@mvp-acceptance.test
      ]
    end

    # -- H-07 cleanup: the journey commits real rows, so it removes them ----
    # Dynamic analytics tables go first (they are not FK-bound), then the
    # metadata rows in foreign-key-safe order.
    def cleanup_acceptance_data!
      users = User.where(email_address: acceptance_emails)
      org_ids = Membership.where(user_id: users).pluck(:organization_id).uniq

      drop_dynamic_analytics_tables!(org_ids) if org_ids.any?

      if org_ids.any?
        QueryExecution.where(organization_id: org_ids).delete_all
        AuditEvent.where(organization_id: org_ids).delete_all
        DashboardWidget.where(dashboard_id: Dashboard.where(organization_id: org_ids)).delete_all
        IngestionBatch.where(organization_id: org_ids).delete_all
        SyncJob.where(organization_id: org_ids).delete_all
        Dashboard.where(organization_id: org_ids).destroy_all
        Report.where(organization_id: org_ids).destroy_all
        Dataset.where(organization_id: org_ids).destroy_all
        DataTable.where(organization_id: org_ids).delete_all
        DataSource.where(organization_id: org_ids).destroy_all
        Membership.where(organization_id: org_ids).delete_all
        Organization.where(id: org_ids).delete_all
      end

      # Always: an early example failure can leave a registered user with no
      # organization yet (its memberships and sessions go with it).
      users.destroy_all
    end

    def drop_dynamic_analytics_tables!(org_ids)
      table_ids = DataTable.where(organization_id: org_ids).ids
      batch_ids = IngestionBatch.where(organization_id: org_ids).ids
      source_ids = DataSource.where(organization_id: org_ids).ids
      dataset_ids = Dataset.where(organization_id: org_ids).ids

      tracked = tracked_table_matcher(table_ids, batch_ids, source_ids, dataset_ids)
      connection = PG.connect(dbname: ActiveRecord::Base.connection_db_config.configuration_hash[:database])
      connection.exec(
        "SELECT table_schema, table_name FROM information_schema.tables " \
        "WHERE table_schema IN ('raw', 'staging', 'analytics')"
      ).each do |row|
        next unless tracked.call(row["table_schema"], row["table_name"])

        # The matcher above guarantees the identifier shape (internal ids
        # only, same convention SchemaManager enforces), so interpolation is
        # safe here.
        connection.exec("DROP TABLE IF EXISTS #{row['table_schema']}.#{row['table_name']}")
      end
      connection.close
    end

    def tracked_table_matcher(table_ids, batch_ids, source_ids, dataset_ids)
      id_group = ->(ids) { ids.empty? ? "(?!x)x" : ids.join("|") }
      tables = /\Adt(?:#{id_group.call(table_ids)})\z/
      datasets = /\Ads(?:#{id_group.call(dataset_ids)})\z/
      batches = /\Ab(?:#{id_group.call(batch_ids)})\z/
      dataset_versions = /\Ads(?:#{id_group.call(dataset_ids)})_v\d+\z/
      raw_batches = /\As(?:#{id_group.call(source_ids)})_b\d+\z/

      lambda do |schema, table|
        case schema
        when "analytics" then tables.match?(table) || datasets.match?(table)
        when "staging" then batches.match?(table) || dataset_versions.match?(table)
        when "raw" then raw_batches.match?(table)
        end
      end
    end
end
