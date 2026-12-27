require "rails_helper"

# Sync status surface system spec (Capybara, rack_test driver:
# server-rendered frame markup). Covers the application-ui-experience
# scenarios: the status surface is marked for in-place auto-refresh only
# while an operation is in progress, and the server-rendered content (plus
# manual reload) remains the no-JavaScript path.
RSpec.describe "Sync status surface", type: :system do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }
  let(:source) do
    create(:data_source, organization:, adapter_type: "postgresql", name: "Sales DB",
                         configuration: ConnectorTestDatabase.reader_configuration,
                         credentials: ConnectorTestDatabase.reader_credentials)
  end

  before do
    driven_by :rack_test
    create(:membership, organization:, user: admin, role: "admin")
    visit new_session_path
    fill_in "email_address", with: admin.email_address
    fill_in "password", with: admin.password
    click_on "Sign in"
  end

  it "marks the history surface for auto-refresh while a sync is in progress" do
    create(:sync_job, data_source: source, status: "running")

    visit data_source_sync_jobs_path(source)

    frame = page.find("turbo-frame#sync-history")
    expect(frame["data-controller"]).to eq("auto-refresh")
    expect(frame["data-auto-refresh-active-value"]).to eq("true")
    expect(frame).to have_css("span", text: "Running")
  end

  it "does not poll when every operation is terminal" do
    create(:sync_job, data_source: source, status: "succeeded")

    visit data_source_sync_jobs_path(source)

    frame = page.find("turbo-frame#sync-history")
    expect(frame["data-auto-refresh-active-value"]).to eq("false")
  end

  it "keeps the status readable as server-rendered text without JavaScript" do
    create(:sync_job, data_source: source, status: "failed")

    visit data_source_sync_jobs_path(source)

    expect(page).to have_css("span", text: "Failed")
    expect(page).to have_link("Back to source")
  end
end
