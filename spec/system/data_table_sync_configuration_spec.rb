require "rails_helper"

# I-01 — sync configuration system spec (Capybara, rack_test driver: the flow
# is a plain form round-trip, no JavaScript involved). Covers the observable
# outcomes of the acceptance criteria: both strategies persist and render,
# and an invalid configuration surfaces a clear error.
RSpec.describe "Configuring the sync strategy of a table", type: :system do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let!(:source) { create(:data_source, organization:, name: "Sales DB") }
  let!(:table) do
    create(:data_table, data_source: source, table_name: "connector_items",
                        columns_metadata: [
                          { "name" => "id", "type" => "integer", "nullable" => false },
                          { "name" => "updated_at", "type" => "timestamp", "nullable" => false }
                        ])
  end

  before do
    driven_by :rack_test

    create(:membership, organization:, user: analyst, role: "analyst")

    visit new_session_path
    fill_in "email_address", with: analyst.email_address
    fill_in "password", with: analyst.password
    click_on "Sign in"
  end

  it "configures and persists an incremental strategy" do
    visit data_source_data_tables_path(source)

    expect(page).to have_content("connector_items")
    expect(page).to have_content("full refresh")

    click_on "Configure"

    expect(page).to have_content("Sync configuration — connector_items")

    choose "Incremental (read only rows after the cursor)"
    select "updated_at", from: "Cursor column"
    check "pk_id"
    click_on "Save sync configuration"

    expect(page).to have_content("Sync configuration for \"connector_items\" saved.")
    expect(table.reload).to be_incremental
      .and have_attributes(cursor_column: "updated_at", primary_key_metadata: [ "id" ])

    # The configured strategy survives a reload.
    visit data_source_data_tables_path(source)
    expect(page).to have_content("incremental")
  end

  it "renders a clear error for an invalid configuration and keeps the table unchanged" do
    visit edit_data_source_data_table_sync_configuration_path(source, table)

    choose "Incremental (read only rows after the cursor)"
    click_on "Save sync configuration"

    expect(page).to have_content("must include a cursor column for incremental sync")
    expect(table.reload).to be_full_refresh
  end

  it "falls back to full refresh when the cursor column disappears on re-discovery" do
    table.update!(sync_strategy: "incremental", sync_configuration: { "cursor_column" => "updated_at" })

    visit data_source_data_tables_path(source)
    expect(page).to have_content("incremental")

    table.refresh_from!(name: "connector_items", columns: [ { name: "id", type: "integer" } ])

    visit data_source_data_tables_path(source)
    expect(page).to have_content("full refresh")
  end
end
