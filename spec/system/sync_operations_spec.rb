require "rails_helper"

# I-10 — sync operations system spec (Capybara, rack_test driver: plain form
# round-trips, no JavaScript). Covers the observable operator flow: trigger a
# sync from the source page, the pipeline runs, and the history reflects the
# live status with counters; a Viewer sees no trigger surface.
RSpec.describe "Sync operations", type: :system do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }
  let(:source) do
    create(:data_source, organization:, adapter_type: "postgresql", name: "Sales DB",
                         configuration: ConnectorTestDatabase.reader_configuration,
                         credentials: ConnectorTestDatabase.reader_credentials)
  end
  let(:items_table) do
    create(:data_table, organization:, data_source: source, table_name: "connector_items",
                        selected_for_ingestion: true,
                        columns_metadata: [
                          { "name" => "id", "type" => "integer", "nullable" => false },
                          { "name" => "name", "type" => "text", "nullable" => false },
                          { "name" => "amount", "type" => "integer", "nullable" => false },
                          { "name" => "updated_at", "type" => "timestamp without time zone",
                            "nullable" => false }
                        ])
  end

  before do
    driven_by :rack_test
    create(:membership, organization:, user: admin, role: "admin")
    ConnectorTestDatabase.reset
    items_table
    visit new_session_path
    fill_in "email_address", with: admin.email_address
    fill_in "password", with: admin.password
    click_on "Sign in"
  end

  it "triggers a sync from the source page and the history reflects the run" do
    visit data_source_path(source)

    expect(page).to have_content("Sync now (selected tables)")
    perform_enqueued_jobs do
      click_on "Sync now (selected tables)"
    end

    expect(page).to have_content("Sync started for \"Sales DB\"")
    expect(page).to have_content("Sync history — Sales DB")
    # application-ui-experience: statuses render as humanized badge text
    expect(page).to have_content("Succeeded")
    expect(page).to have_css("span", text: "Succeeded")
    expect(page).to have_content("connector_items")
    expect(page).to have_content("26")
  end

  it "triggers a single-table sync from the tables page" do
    visit data_source_data_tables_path(source)

    within("tr", text: "connector_items") do
      click_on "Sync"
    end

    expect(page).to have_content("Sync started for \"Sales DB\"")
    expect(SyncDataSourceJob).to have_been_enqueued
      .with(organization.id, source.id, admin.id, [ items_table.id ])
  end

  it "shows the empty history state before any sync" do
    visit data_source_sync_jobs_path(source)

    expect(page).to have_content("No syncs yet")
    expect(page).to have_content("Sync now (selected tables)")
  end

  it "hides the trigger surface from a viewer (UI half; server-side denial is covered by request specs)" do
    viewer = create(:user)
    create(:membership, organization:, user: viewer, role: "viewer")
    visit root_path
    click_on "Sign out"
    visit new_session_path
    fill_in "email_address", with: viewer.email_address
    fill_in "password", with: viewer.password
    click_on "Sign in"

    visit data_source_sync_jobs_path(source)

    expect(page).to have_current_path(root_path)
  end
end
