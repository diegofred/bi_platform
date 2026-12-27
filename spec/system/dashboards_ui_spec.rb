require "rails_helper"

# Dashboard pages system spec (Capybara, rack_test driver). Covers the
# application-ui-experience scenarios for the dashboards: styled tables
# with visibility badges, empty state with next action, and the read mode's
# widget grid and global filter form presentation. The builder's round-trip
# behavior is covered by dashboard_builder_spec and the filters by
# dashboard_global_filters_spec.
RSpec.describe "Dashboards UI", type: :system do
  let(:organization) { create(:organization) }
  let(:owner) { create(:user) }

  before do
    driven_by :rack_test
    create(:membership, organization:, user: owner, role: "owner")
    visit new_session_path
    fill_in "email_address", with: owner.email_address
    fill_in "password", with: owner.password
    click_on "Sign in"
  end

  it "presents the index as a styled table with visibility badges" do
    create(:dashboard, organization:, name: "Ops overview")

    visit dashboards_path

    expect(page).to have_css("h1", text: "Dashboards")
    within("table") do
      expect(page).to have_link("Ops overview")
      expect(page).to have_css("span", text: "Members")
    end
  end

  it "presents an empty state with the next action when no dashboards exist" do
    visit dashboards_path

    expect(page).to have_text("No dashboards yet.")
    expect(page).to have_link("New dashboard")
  end

  it "presents the read mode with the widget grid and its empty state" do
    dashboard = create(:dashboard, organization:, name: "Ops overview")

    visit dashboard_path(dashboard)

    expect(page).to have_css("h1", text: "Ops overview")
    expect(page).to have_content("No widgets yet.")
    expect(page).to have_css(".dashboard-grid")
  end
end
