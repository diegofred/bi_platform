require "rails_helper"

# Transient feedback system spec (Capybara, rack_test driver: server-rendered
# markup). Covers the toast scenarios of the application-ui-experience spec:
# flash feedback renders as a dismissible toast inside a polite live region,
# readable as text, instead of the inline styled flash divs.
RSpec.describe "Flash feedback as toasts", type: :system do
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

  it "presents a success flash as a dismissible toast in a live region" do
    visit new_dashboard_path
    fill_in "Name", with: "Ops overview"
    click_on "Create Dashboard"

    expect(page).to have_css('#toasts[aria-live="polite"]')
    within('#toasts[aria-live="polite"]') do
      expect(page).to have_text('Dashboard "Ops overview" created.')
      expect(page).to have_css('[role="status"]')
      expect(page).to have_button("Dismiss notification")
    end
  end

  it "presents an error flash as an assertive toast in a live region" do
    dashboard = create(:dashboard, organization:, name: "Ops overview")
    visit edit_dashboard_path(dashboard)
    click_on "Add widget"

    within('#toasts[aria-live="polite"]') do
      expect(page).to have_text("Choose a report to add as a widget.")
      expect(page).to have_css('[role="alert"]')
    end
  end
end
