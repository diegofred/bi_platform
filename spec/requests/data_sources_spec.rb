require "rails_helper"

RSpec.describe "Data sources", type: :request do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }

  before do
    create(:membership, organization:, user: admin, role: "admin")
    sign_in admin
  end

  describe "GET /data_sources" do
    it "lists the organization's sources" do
      source = create(:data_source, organization:, name: "Sales DB")

      get data_sources_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Sales DB")
      expect(response.body).not_to include("s3cr3t-pw")
      expect(DataSource.where(organization:)).to contain_exactly(source)
    end

    it "renders JSON without secrets (D-01 AC 2)" do
      create(:data_source, organization:, name: "Sales DB")

      get data_sources_path, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Sales DB")
      expect(response.body).not_to include("s3cr3t-pw")
      expect(response.body).not_to include("credentials_ciphertext")
    end

    it "denies an analyst" do
      analyst = create(:user)
      create(:membership, organization:, user: analyst, role: "analyst")
      sign_in analyst

      get data_sources_path

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "denies a viewer" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      get data_sources_path

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end
  end

  describe "GET /data_sources/:id" do
    it "shows a source without rendering secrets" do
      source = create(:data_source, organization:, name: "Sales DB")

      get data_source_path(source)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Sales DB")
      expect(response.body).not_to include("s3cr3t-pw")
    end

    it "returns 404 for a source of another organization" do
      foreign_source = create(:data_source)

      get data_source_path(foreign_source)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST /data_sources" do
    let(:valid_params) do
      { data_source: {
        name: "Sales DB",
        adapter_type: "postgresql",
        configuration: { host: "db.example.com", port: 5432 },
        credentials: { username: "bi_reader", password: "s3cr3t-pw" }
      } }
    end

    it "creates a source in the current organization with encrypted credentials" do
      expect { post data_sources_path, params: valid_params }.to change(DataSource, :count).by(1)

      source = DataSource.order(:id).last
      expect(source).to have_attributes(
        name: "Sales DB",
        adapter_type: "postgresql",
        organization_id: organization.id,
        status: "active"
      )
      expect(source.credentials).to eq("username" => "bi_reader", "password" => "s3cr3t-pw")
      expect(source.attributes_before_type_cast["credentials_ciphertext"]).not_to include("s3cr3t-pw")
      expect(response).to redirect_to(data_source_path(source))
    end

    it "accepts the HTML form's JSON textareas" do
      post data_sources_path, params: { data_source: {
        name: "Sales DB",
        adapter_type: "postgresql",
        configuration_json: '{"host":"db.example.com"}',
        credentials_json: '{"username":"bi_reader","password":"s3cr3t-pw"}'
      } }

      source = DataSource.order(:id).last
      expect(source.configuration).to eq("host" => "db.example.com")
      expect(source.credentials).to eq("username" => "bi_reader", "password" => "s3cr3t-pw")
    end

    it "rejects an unknown adapter type without creating a source" do
      expect do
        post data_sources_path, params: valid_params.deep_merge(data_source: { adapter_type: "oracle" })
      end.not_to change(DataSource, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Adapter type")
    end

    it "rejects invalid configuration JSON with a safe message" do
      post data_sources_path, params: { data_source: {
        name: "Sales DB", adapter_type: "postgresql", configuration_json: "{not json"
      } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("must be valid JSON")
      expect(DataSource.count).to eq(0)
    end

    it "denies a viewer" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      expect { post data_sources_path, params: valid_params }.not_to change(DataSource, :count)

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end
  end

  describe "PATCH /data_sources/:id" do
    let!(:source) { create(:data_source, organization:, name: "Sales DB") }

    it "updates non-secret attributes" do
      patch data_source_path(source), params: { data_source: { name: "Renamed DB" } }

      expect(source.reload.name).to eq("Renamed DB")
      expect(response).to redirect_to(data_source_path(source))
    end

    it "keeps the stored credentials when the credentials field is blank" do
      original = source.attributes_before_type_cast["credentials_ciphertext"]

      patch data_source_path(source), params: { data_source: { name: "Renamed DB" } }

      expect(source.reload.attributes_before_type_cast["credentials_ciphertext"]).to eq(original)
      expect(source.credentials).to eq("username" => "bi_reader", "password" => "s3cr3t-pw")
    end

    it "re-encrypts replaced credentials" do
      patch data_source_path(source), params: { data_source: {
        credentials_json: '{"username":"rotated","password":"new-pw"}'
      } }

      raw = source.reload.attributes_before_type_cast["credentials_ciphertext"]
      expect(raw).not_to include("new-pw")
      expect(source.credentials).to eq("username" => "rotated", "password" => "new-pw")
    end

    it "returns 404 for a source of another organization" do
      foreign_source = create(:data_source)

      patch data_source_path(foreign_source), params: { data_source: { name: "Hacked" } }

      expect(response).to have_http_status(:not_found)
    end

    it "denies an analyst" do
      analyst = create(:user)
      create(:membership, organization:, user: analyst, role: "analyst")
      sign_in analyst

      patch data_source_path(source), params: { data_source: { name: "Renamed DB" } }

      expect(source.reload.name).to eq("Sales DB")
      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end
  end

  describe "DELETE /data_sources/:id" do
    let!(:source) { create(:data_source, organization:, name: "Sales DB") }

    it "deletes the source (no orphan credentials: they live in the row)" do
      expect { delete data_source_path(source) }.to change(DataSource, :count).by(-1)

      expect(response).to redirect_to(data_sources_path)
      expect { DataSource.find(source.id) }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "returns 404 for a source of another organization" do
      foreign_source = create(:data_source)

      expect { delete data_source_path(foreign_source) }.not_to change(DataSource, :count)

      expect(response).to have_http_status(:not_found)
    end

    it "denies a viewer" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      expect { delete data_source_path(source) }.not_to change(DataSource, :count)

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end
  end

  describe "POST /data_sources/:id/test_connection (D-05)" do
    let!(:source) { create(:data_source, organization:) }

    it "enqueues the job with server-resolved tenant ids and redirects" do
      expect {
        post test_connection_data_source_path(source)
      }.to have_enqueued_job(TestDataSourceConnectionJob)
           .with(organization.id, source.id, admin.id).on_queue("default")

      expect(response).to redirect_to(data_source_path(source))
      expect(flash[:notice]).to eq("Connection test started.")
    end

    it "returns 404 for a source of another organization" do
      foreign_source = create(:data_source)

      expect {
        post test_connection_data_source_path(foreign_source)
      }.not_to have_enqueued_job(TestDataSourceConnectionJob)

      expect(response).to have_http_status(:not_found)
    end

    it "denies a viewer" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      expect {
        post test_connection_data_source_path(source)
      }.not_to have_enqueued_job(TestDataSourceConnectionJob)

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end
  end

  describe "POST /data_sources/:id/discover_schema (D-05)" do
    let!(:source) { create(:data_source, organization:) }

    it "enqueues the job with server-resolved tenant ids and redirects" do
      expect {
        post discover_schema_data_source_path(source)
      }.to have_enqueued_job(DiscoverDataSourceSchemaJob)
           .with(organization.id, source.id, admin.id).on_queue("default")

      expect(response).to redirect_to(data_source_path(source))
      expect(flash[:notice]).to eq("Schema discovery started.")
    end

    it "returns 404 for a source of another organization" do
      foreign_source = create(:data_source)

      expect {
        post discover_schema_data_source_path(foreign_source)
      }.not_to have_enqueued_job(DiscoverDataSourceSchemaJob)

      expect(response).to have_http_status(:not_found)
    end

    it "denies an analyst" do
      analyst = create(:user)
      create(:membership, organization:, user: analyst, role: "analyst")
      sign_in analyst

      expect {
        post discover_schema_data_source_path(source)
      }.not_to have_enqueued_job(DiscoverDataSourceSchemaJob)

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end
  end

  describe "show page status display (D-05 AC 1)" do
    let!(:source) { create(:data_source, organization:) }

    it "renders the recorded test outcome and safe error" do
      source.update!(last_test_outcome: "failed", last_test_error: "could not connect to the PostgreSQL server")

      get data_source_path(source)

      # application-ui-experience: the outcome renders as a label/value pair
      expect(response.body).to include("Test outcome")
      expect(response.body).to include("failed")
      expect(response.body).to include("could not connect to the PostgreSQL server")
    end

    it "renders discovered tables" do
      create(:data_table, data_source: source, organization:, table_name: "connector_items",
                          columns_metadata: [ { "name" => "id" }, { "name" => "amount" } ])

      get data_source_path(source)

      expect(response.body).to include("connector_items")
      expect(response.body).to include("2 columns")
    end
  end

  describe "UI hiding of unauthorized actions (T-03 AC 3)" do
    it "hides the Data sources link from an analyst on the home page" do
      analyst = create(:user)
      create(:membership, organization:, user: analyst, role: "analyst")
      sign_in analyst

      get root_path

      expect(response.body).not_to include(data_sources_path)
    end

    it "shows the Data sources link to an admin" do
      get root_path

      expect(response.body).to include(data_sources_path)
    end
  end
end
