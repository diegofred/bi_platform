require "rails_helper"

# Application shell system spec (Capybara, rack_test driver: server-rendered
# markup and ARIA attributes; JavaScript behavior is asserted through the
# attributes the Stimulus controllers consume). Covers the shell scenarios of
# the application-ui-experience spec: grouped sidebar navigation with
# active-section highlighting, account menu, skip link, mobile drawer markup,
# and role-gated link visibility.
RSpec.describe "Application shell", type: :system do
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

  it "presents the sidebar shell with grouped navigation and a skip link" do
    visit root_path

    expect(page).to have_css('a[href="#main-content"]', text: "Skip to content")
    expect(page).to have_css('aside[aria-label="Main navigation"]')
    within('aside[aria-label="Main navigation"]') do
      expect(page).to have_link("Home", href: root_path)
      expect(page).to have_link("Data sources", href: data_sources_path)
      expect(page).to have_link("Datasets", href: datasets_path)
      expect(page).to have_link("Reports", href: reports_path)
      expect(page).to have_link("Dashboards", href: dashboards_path)
      expect(page).to have_link("Members", href: memberships_path)
    end
  end

  it "highlights the current section while each page keeps its content" do
    visit data_sources_path
    expect(page).to have_css('aside[aria-label="Main navigation"] a[aria-current="page"]',
                             text: "Data sources")

    visit datasets_path
    expect(page).to have_css('aside[aria-label="Main navigation"] a[aria-current="page"]',
                             text: "Datasets")
  end

  it "shows the account menu with the signed-in user and sign out" do
    visit root_path

    within('aside[aria-label="Main navigation"]') do
      expect(page).to have_content(owner.email_address)
      expect(page).to have_button("Sign out")
    end
  end

  it "keeps role-gated section links hidden for a viewer" do
    click_button "Sign out"

    viewer = create(:user)
    create(:membership, organization:, user: viewer, role: "viewer")
    visit new_session_path
    fill_in "email_address", with: viewer.email_address
    fill_in "password", with: viewer.password
    click_on "Sign in"

    visit root_path
    within('aside[aria-label="Main navigation"]') do
      expect(page).to have_link("Reports", href: reports_path)
      expect(page).to have_link("Dashboards", href: dashboards_path)
      expect(page).to have_no_link("Data sources")
      expect(page).to have_no_link("Datasets")
      expect(page).to have_no_link("Members")
    end
  end

  it "renders the mobile top bar and drawer navigation" do
    visit root_path

    menu = page.find('button[aria-controls="mobile-nav-drawer"]')
    expect(menu["aria-expanded"]).to eq("false")
    expect(page).to have_css('#mobile-nav-drawer[role="dialog"][aria-modal="true"]',
                             visible: :hidden)
  end

  it "renders public entry pages in the centered entry layout" do
    visit new_session_path

    expect(page).to have_css("main#main-content", text: "BI Platform")
    expect(page).to have_field("email_address")
    expect(page).to have_no_css('aside[aria-label="Main navigation"]')
  end
end
