require "rails_helper"

# Dataset detail sections system spec (Capybara, rack_test driver:
# server-rendered frame markup and URL contract; the client-side frame swap
# is Turbo's job and is asserted through the frame attributes). Covers the
# application-ui-experience scenarios: section switching updates content in
# place with a loading state, non-default sections lazy-load with
# skeletons, and deep links render the requested section.
RSpec.describe "Dataset sections", type: :system do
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

  it "renders the default section inline and lazy-loads the others" do
    visit dataset_path(dataset)

    expect(page).to have_css("turbo-frame#dataset-dimensions", text: "Dimensions")
    frame = page.find("turbo-frame#dataset-metrics")
    expect(frame["src"]).to eq(dataset_path(dataset, section: "metrics"))
    expect(frame["loading"]).to eq("lazy")
    expect(frame).to have_text("Loading Metrics")
  end

  it "offers a retry action for a section that fails to load" do
    visit dataset_path(dataset)

    frame = page.find("turbo-frame#dataset-metrics")
    within(frame) do
      # The error panel is hidden until the frame fails; the retry control
      # and readable text are its server-rendered contract.
      expect(page).to have_selector("p", text: "Couldn't load the Metrics section",
                                    visible: :hidden)
      expect(page).to have_link("Retry", href: dataset_path(dataset, section: "metrics"),
                                visible: :hidden)
    end
  end

  it "switches to a section with an addressable URL" do
    visit dataset_path(dataset)
    click_on "Metrics"

    expect(page).to have_current_path(dataset_path(dataset, section: "metrics"))
    expect(page).to have_css("turbo-frame#dataset-metrics", text: "No metrics defined yet")
  end

  it "deep-links to a non-default section" do
    visit dataset_path(dataset, section: "validation")

    expect(page).to have_css("turbo-frame#dataset-validation", text: "Validation")
  end
end
