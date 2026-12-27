require "rails_helper"

# Inline form validation system spec (Capybara, rack_test driver:
# server-rendered markup). Covers the application-ui-experience scenarios:
# an invalid management form submission re-renders with errors inline near
# the offending fields and keyboard focus moved to the first error; a valid
# submission confirms with transient feedback (toast) without a browser
# reload (Turbo Drive handles the swap).
RSpec.describe "Inline form validation", type: :system do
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

  it "re-renders an invalid form with inline errors and focus on the first error" do
    visit new_data_source_path
    fill_in "Name", with: ""
    click_on "Create Data source"

    # The form re-renders (422) with the error inline near the field and
    # keyboard focus moved to the first error.
    expect(page).to have_selector("p", text: "Name can't be blank")
    input = page.find("#data_source_name")
    expect(input["autofocus"]).to be_present
  end

  it "confirms a valid submission with a toast" do
    visit new_data_source_path
    fill_in "Name", with: "Sales DB"
    select "postgresql", from: "Adapter"
    click_on "Create Data source"

    within('#toasts[aria-live="polite"]') do
      expect(page).to have_text("Sales DB")
    end
  end
end
