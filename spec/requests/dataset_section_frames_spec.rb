require "rails_helper"

# Dataset section frame responses (application-ui-experience): a Turbo Frame
# request for a non-default section returns only that section's frame
# content, so switching sections updates the page in place without a full
# reload. Cross-organization access stays denied (T-03/T-04 posture).
RSpec.describe "Dataset section frames", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization:) }

  before do
    create(:membership, organization:, user: analyst, role: "analyst")
    sign_in analyst
  end

  it "responds to a frame request with only the requested section frame" do
    get dataset_path(dataset, section: "metrics"),
        headers: { "Turbo-Frame" => "dataset-metrics" }

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('turbo-frame id="dataset-metrics"')
    expect(response.body).to include("Metrics")
    expect(response.body).not_to include("<!DOCTYPE html>")
    expect(response.body).not_to include('turbo-frame id="dataset-dimensions"')
  end

  it "ignores an unknown section parameter" do
    get dataset_path(dataset, section: "nope"),
        headers: { "Turbo-Frame" => "dataset-nope" }

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("nope")
  end

  it "denies a cross-organization dataset" do
    other_org = create(:organization)
    other = create(:dataset, :with_items_schema, organization: other_org)

    get dataset_path(other, section: "metrics"),
        headers: { "Turbo-Frame" => "dataset-metrics" }

    expect(response).to have_http_status(:not_found)
  end
end
