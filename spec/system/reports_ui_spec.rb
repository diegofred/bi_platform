require "rails_helper"

# Report pages system spec (Capybara, rack_test driver). Covers the
# application-ui-experience scenarios for the Insights section: styled
# tables with status badges, empty state with next action, the query
# definition as a structured panel (no raw JSON dump), and the chart card
# states around the preserved ChartDataBuilder contract.
RSpec.describe "Reports UI", type: :system do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization:, name: "Sales model") }

  before do
    driven_by :rack_test
    create(:membership, organization:, user: analyst, role: "analyst")
    visit new_session_path
    fill_in "email_address", with: analyst.email_address
    fill_in "password", with: analyst.password
    click_on "Sign in"
  end

  it "presents the index as a styled table with status badges" do
    create(:report, organization:, dataset:, name: "Quarterly sales")

    visit reports_path

    expect(page).to have_css("h1", text: "Reports")
    within("table") do
      expect(page).to have_link("Quarterly sales")
      expect(page).to have_css("span", text: "Active")
    end
  end

  it "presents an empty state with the next action when no reports exist" do
    visit reports_path

    expect(page).to have_text("No reports yet")
    expect(page).to have_link("New report")
  end

  it "presents the query definition as a structured panel, not a JSON dump" do
    report = create(:report, organization:, dataset:, name: "Quarterly sales")

    visit report_path(report)

    expect(page).to have_content("Query definition")
    expect(page).to have_content(dataset.name)
    expect(page).to have_no_selector("pre", text: /"dimensions"/)
  end

  it "presents the run surface with its safe states and action buttons" do
    report = create(:report, :with_items_definition, organization:, dataset:, name: "Quarterly sales")

    visit report_path(report)

    # Not-run state (the chart rendering itself is covered by
    # report_visualization_spec against a materialized dataset).
    expect(page).to have_content("This report has not been run in this session yet.")
    expect(page).to have_button("Run report")
    expect(page).to have_button("Export CSV")
  end
end
