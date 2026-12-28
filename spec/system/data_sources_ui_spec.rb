require "rails_helper"

# Data source pages system spec (Capybara, rack_test driver). Covers the
# application-ui-experience scenarios for the Data section: styled tables
# with status badges whose meaning is text, an empty state with the next
# action, and the source detail's action surface.
RSpec.describe "Data sources UI", type: :system do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }

  before do
    driven_by :rack_test
    create(:membership, organization:, user: admin, role: "admin")
    visit new_session_path
    fill_in "email_address", with: admin.email_address
    fill_in "password", with: admin.password
    click_on "Sign in"
  end

  it "presents the index as a styled table with status badges" do
    create(:data_source, organization:, name: "Sales DB", adapter_type: "postgresql",
                         status: "active")

    visit data_sources_path

    expect(page).to have_css("h1", text: "Data sources")
    within("table") do
      expect(page).to have_link("Sales DB")
      expect(page).to have_css("span", text: "Active")
      expect(page).to have_css("span", text: "Postgresql")
    end
  end

  it "presents an empty state with the next action when no sources exist" do
    visit data_sources_path

    expect(page).to have_text("No data sources yet")
    expect(page).to have_link("New data source")
  end

  it "presents the source detail with status badge and its action surface" do
    source = create(:data_source, organization:, name: "Sales DB",
                                  adapter_type: "postgresql", status: "active")
    create(:data_table, organization:, data_source: source, table_name: "connector_items",
                        selected_for_ingestion: true)

    visit data_source_path(source)

    expect(page).to have_css("h1", text: "Sales DB")
    expect(page).to have_css("span", text: "Active")
    expect(page).to have_button("Test connection")
    expect(page).to have_button("Discover schema")
    expect(page).to have_button("Sync now (selected tables)")
    expect(page).to have_link("Sync history")
    expect(page).to have_link("Browse tables and select for ingestion")
  end

  it "presents the table-selection screen in the shared vocabulary" do
    source = create(:data_source, organization:, name: "Sales DB",
                                  adapter_type: "postgresql", status: "active")
    create(:data_table, organization:, data_source: source, table_name: "connector_items",
                        columns_metadata: [ { "name" => "id", "type" => "integer" },
                                            { "name" => "name", "type" => "text" } ],
                        selected_for_ingestion: true)

    visit data_source_data_tables_path(source)

    expect(page).to have_css("h1", text: "Tables — Sales DB")
    within("table") do
      expect(page).to have_css("td.font-mono", text: "connector_items")
      # The selection state is a badge (text + tone), never a bare yes/no.
      expect(page).to have_css("span", text: "Selected")
      expect(page).not_to have_content(/\byes\b/)
      # Column detail is a count trigger plus its supplementary popover.
      expect(page).to have_button("2 columns")
      trigger = page.find("button[popovertarget]")
      tooltip = page.find("##{trigger['aria-describedby']}")
      expect(tooltip).to have_text("id (integer)")
    end
  end

  it "presents the table-selection empty state with the next action" do
    source = create(:data_source, organization:, name: "Sales DB",
                                  adapter_type: "postgresql", status: "active")

    visit data_source_data_tables_path(source)

    expect(page).to have_text("No tables discovered yet")
    expect(page).to have_link("Run discovery from the source page")
  end

  it "opens supplementary detail in an accessible side panel" do
    source = create(:data_source, organization:, name: "Sales DB",
                                  adapter_type: "postgresql", status: "active")

    visit data_source_path(source)

    expect(page).to have_button("View configuration")
    dialog = page.find("dialog#configuration-panel")
    expect(dialog["aria-label"]).to eq("Data source configuration")
    within(dialog) do
      expect(page).to have_content("Configuration")
      expect(page).to have_button("Close")
    end
  end

  it "asks for confirmation before a destructive action" do
    source = create(:data_source, organization:, name: "Sales DB",
                                  adapter_type: "postgresql", status: "active")

    visit data_source_path(source)

    button = page.find("form button", text: "Delete")
    expect(button["data-turbo-confirm"]).to eq("Delete this data source? This cannot be undone.")
    # The shared confirm dialog is rendered by the layout.
    expect(page).to have_css("dialog#turbo-confirm")
    within("dialog#turbo-confirm") do
      expect(page).to have_button("Cancel")
      expect(page).to have_button("Confirm")
    end
  end
end
