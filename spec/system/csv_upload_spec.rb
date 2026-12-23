require "rails_helper"

# I-06 — upload flow system spec (Capybara, rack_test driver: the upload is a
# plain form round-trip, no JavaScript involved). Covers the observable
# states of the upload surface: form present/absent, current-file state,
# success notice and validation error alert.
RSpec.describe "Uploading a CSV file", type: :system do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }
  let!(:source) do
    create(:data_source, organization:, adapter_type: "csv", name: "Uploads",
                         configuration: {}, credentials: {})
  end

  before do
    driven_by :rack_test
    CsvUploadStore.root.mkpath
    CsvUploadStore.clear!

    create(:membership, organization:, user: admin, role: "admin")
    visit new_session_path
    fill_in "email_address", with: admin.email_address
    fill_in "password", with: admin.password
    click_on "Sign in"
  end

  after { CsvUploadStore.clear! }

  def csv_file(name, content)
    path = CsvUploadStore.root.join(name)
    path.write(content)
    path
  end

  it "shows the upload surface for a csv source and ingests a valid file" do
    visit data_source_path(source)

    expect(page).to have_content("Upload CSV file")
    expect(page).to have_content("No file uploaded yet.")

    attach_file "file", csv_file("sales.csv", "id,name\n1,Ada\n2,Grace\n")
    click_on "Upload and ingest"

    expect(page).to have_content("sales.csv\" uploaded; ingestion started")
    expect(page).to have_content("Current file: sales.csv")
    expect(CsvUploadIngestionJob).to have_been_enqueued
    expect(source.reload.configuration["table_name"]).to eq("sales")
  end

  it "rejects an executable renamed .csv with a visible safe error" do
    executable = csv_file("evil.csv", "\x7FELF\x02\x01\x01".b + ("\0" * 16) + "binary")

    visit data_source_path(source)
    attach_file "file", executable
    click_on "Upload and ingest"

    expect(page).to have_content("The file content is not CSV")
    expect(page).to have_content("No file uploaded yet.")
    expect(CsvUploadIngestionJob).not_to have_been_enqueued
  end

  it "hides the upload surface from a viewer (UI mirrors the server-side denial)" do
    viewer = create(:user)
    create(:membership, organization:, user: viewer, role: "viewer")
    visit new_session_path
    fill_in "email_address", with: viewer.email_address
    fill_in "password", with: viewer.password
    click_on "Sign in"

    visit data_source_path(source)

    expect(page).not_to have_content("Upload CSV file")
    # The endpoint itself is denied server-side for a viewer — proven by the
    # request spec (spec/requests/data_source_uploads_spec.rb).
  end
end
