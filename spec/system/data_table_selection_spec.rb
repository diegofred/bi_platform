require "rails_helper"

# D-06 — select-and-save system spec (Capybara, rack_test driver: the flow is
# a plain form round-trip, no JavaScript involved).
RSpec.describe "Selecting tables for ingestion", type: :system do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let!(:source) { create(:data_source, organization:, name: "Sales DB") }

  before do
    driven_by :rack_test

    create(:membership, organization:, user: analyst, role: "analyst")
    create(:data_table, data_source: source, table_name: "connector_items",
                        display_name: "Connector items",
                        columns_metadata: [
                          { "name" => "id", "type" => "integer", "nullable" => false },
                          { "name" => "name", "type" => "text", "nullable" => true }
                        ])
    create(:data_table, data_source: source, table_name: "connector_lookup")

    visit new_session_path
    fill_in "email_address", with: analyst.email_address
    fill_in "password", with: analyst.password
    click_on "Sign in"
  end

  it "browses the discovered schema and persists the selection" do
    visit data_source_data_tables_path(source)

    expect(page).to have_content("connector_items")
    expect(page).to have_content("id (integer)")
    expect(page).to have_content("name (text)")

    items_row = source.data_tables.find_by(table_name: "connector_items")
    within all("tr").find { |row| row.has_content?("connector_items") } do
      fill_in "display_name_#{items_row.id}", with: "Sales items"
      check "Selected"
      click_on "Save"
    end

    expect(page).to have_content("Table \"connector_items\" updated.")

    table = source.data_tables.find_by(table_name: "connector_items")
    expect(table).to be_selected_for_ingestion
    expect(table.display_name).to eq("Sales items")

    # The selection survives a reload.
    visit data_source_data_tables_path(source)
    expect(page).to have_checked_field("Selected", wait: 0)
  end

  it "shows the empty state before discovery" do
    source.data_tables.destroy_all

    visit data_source_data_tables_path(source)

    expect(page).to have_content("No tables discovered yet")
  end
end
