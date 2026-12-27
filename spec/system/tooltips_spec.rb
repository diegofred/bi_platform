require "rails_helper"

# Tooltip system spec (Capybara, rack_test driver: server-rendered markup).
# Covers the application-ui-experience scenario: icon-only actions expose a
# supplementary hint through a keyboard-reachable, dismissible tooltip
# (native Popover API), and the meaning never depends on the tooltip — the
# trigger keeps its accessible name as text.
RSpec.describe "Tooltips", type: :system do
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

  it "exposes a supplementary hint on the icon-only dismiss action" do
    visit new_dashboard_path
    fill_in "Name", with: "Ops overview"
    click_on "Create Dashboard"

    button = page.find("button[popovertarget]")
    tip_id = button["aria-describedby"]
    expect(tip_id).to be_present

    tooltip = page.find("##{tip_id}")
    expect(tooltip["popover"]).to eq("")
    expect(tooltip).to have_text("Dismiss notification")

    # The meaning does not depend on the tooltip: the accessible name is
    # carried by the button's own text.
    expect(button).to have_text("Dismiss notification")
  end
end
