require "rails_helper"

# I-08 — guided configuration fields for the REST API adapter on the
# DataSource form. They post into the nested configuration/credentials the
# connector reads; blank values keep the stored ones (write-only
# credentials, D-01 AC 2) and the advanced JSON textareas still win when
# filled.
RSpec.describe "REST API data source configuration fields", type: :request do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }

  before do
    create(:membership, organization:, user: admin, role: "admin")
    sign_in admin
  end

  describe "GET /data_sources/:id/edit" do
    it "renders the guided REST fields for a rest_api source" do
      source = create(:data_source, organization:, adapter_type: "rest_api",
                                    configuration: { "base_url" => "https://api.example.com",
                                                     "path" => "/items" })

      get edit_data_source_path(source)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("REST API configuration")
      expect(response.body).to include("api.example.com")
      expect(response.body).not_to include("s3cr3t-pw")
    end

    it "does not render them for other adapters" do
      source = create(:data_source, organization:, adapter_type: "postgresql")

      get edit_data_source_path(source)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("REST API configuration")
    end
  end

  describe "POST /data_sources with guided fields" do
    it "builds the configuration from the guided fields and stores credentials encrypted" do
      expect do
        post data_sources_path, params: {
          data_source: {
            name: "Items API", adapter_type: "rest_api",
            configuration: {
              "base_url" => "https://api.example.com", "path" => "/items",
              "pagination" => "cursor", "per_page" => "50", "auth_type" => "bearer"
            },
            credentials: { "bearer_token" => "guided-secret-token" }
          }
        }
      end.to change(DataSource, :count).by(1)

      source = DataSource.order(:id).last
      # Guided values are stored as posted; the connector casts types at
      # use time (per_page is read through Integer()).
      expect(source.configuration).to include(
        "base_url" => "https://api.example.com", "path" => "/items",
        "pagination" => "cursor", "per_page" => "50", "auth_type" => "bearer"
      )
      expect(source.credentials).to include("bearer_token" => "guided-secret-token")
      # Raw DB value (D-01's assertion shape): the stored ciphertext never
      # contains the plaintext secret.
      raw = source.attributes_before_type_cast["credentials_ciphertext"]
      expect(raw).not_to include("guided-secret-token")
    end

    it "keeps stored values when the guided fields are left blank on edit" do
      source = create(:data_source, organization:, adapter_type: "rest_api",
                                    configuration: { "base_url" => "https://api.example.com",
                                                     "path" => "/items" },
                                    credentials: { "bearer_token" => "stored-secret-token" })

      put data_source_path(source), params: {
        data_source: {
          name: "Items API",
          configuration: { "base_url" => "", "path" => "/customers" },
          credentials: { "bearer_token" => "" }
        }
      }

      source.reload
      expect(source.configuration).to include("base_url" => "https://api.example.com",
                                              "path" => "/customers")
      expect(source.credentials).to include("bearer_token" => "stored-secret-token")
    end

    it "lets the advanced JSON textarea override the guided fields" do
      expect do
        post data_sources_path, params: {
          data_source: {
            name: "Items API", adapter_type: "rest_api",
            configuration: { "base_url" => "https://guided.example.com" },
            credentials: { "bearer_token" => "guided-secret" },
            configuration_json: '{"base_url":"https://json.example.com","path":"/items"}'
          }
        }
      end.to change(DataSource, :count).by(1)

      source = DataSource.order(:id).last
      expect(source.configuration).to include("base_url" => "https://json.example.com",
                                              "path" => "/items")
    end
  end
end
