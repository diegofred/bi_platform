require "rails_helper"

RSpec.describe "Data tables", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:source) { create(:data_source, organization:, name: "Sales DB") }

  before do
    create(:membership, organization:, user: analyst, role: "analyst")
    sign_in analyst
  end

  describe "GET /data_sources/:data_source_id/data_tables (browse)" do
    it "renders tables and columns from columns_metadata (D-06 AC 1)" do
      create(:data_table, data_source: source, table_name: "connector_items",
                          display_name: "Connector items",
                          columns_metadata: [
                            { "name" => "id", "type" => "integer", "nullable" => false },
                            { "name" => "name", "type" => "text", "nullable" => true }
                          ])

      get data_source_data_tables_path(source)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("connector_items")
      expect(response.body).to include("Connector items")
      expect(response.body).to include("id (integer)")
      expect(response.body).to include("name (text)")
    end

    it "renders the empty state with a pointer to discovery" do
      get data_source_data_tables_path(source)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No tables discovered yet")
    end

    it "renders the persisted discovery error safely" do
      source.update!(last_discovery_error: "could not connect to the PostgreSQL server")

      get data_source_data_tables_path(source)

      expect(response.body).to include("could not connect to the PostgreSQL server")
    end

    it "denies a viewer" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      get data_source_data_tables_path(source)

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "returns 404 for a source of another organization" do
      foreign_source = create(:data_source)

      get data_source_data_tables_path(foreign_source)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "PATCH /data_sources/:data_source_id/data_tables/:id (selection)" do
    let!(:table) do
      create(:data_table, data_source: source, table_name: "connector_items",
                          columns_metadata: [ { "name" => "id", "type" => "integer" } ])
    end

    it "persists the selection toggle (D-06 AC 2)" do
      patch data_source_data_table_path(source, table),
            params: { data_table: { selected_for_ingestion: true } }

      expect(table.reload).to be_selected_for_ingestion
      expect(response).to redirect_to(data_source_data_tables_path(source))
    end

    it "persists a display name change" do
      patch data_source_data_table_path(source, table),
            params: { data_table: { display_name: "Sales items" } }

      expect(table.reload.display_name).to eq("Sales items")
    end

    it "re-renders with a safe error on invalid input" do
      patch data_source_data_table_path(source, table),
            params: { data_table: { display_name: "x" * 201 } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Display name")
      expect(table.reload.display_name).not_to eq("x" * 201)
    end

    it "denies a viewer server-side" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      patch data_source_data_table_path(source, table),
            params: { data_table: { selected_for_ingestion: true } }

      expect(table.reload).not_to be_selected_for_ingestion
      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "returns 404 for a table of another organization's source (D-06 AC 3)" do
      foreign_source = create(:data_source)
      foreign_table = create(:data_table, data_source: foreign_source, table_name: "connector_items")

      patch data_source_data_table_path(foreign_source, foreign_table),
            params: { data_table: { selected_for_ingestion: true } }

      expect(response).to have_http_status(:not_found)
      expect(foreign_table.reload).not_to be_selected_for_ingestion
    end

    it "returns 404 when the table does not belong to the given source" do
      other_source = create(:data_source, organization:)
      foreign_table = create(:data_table, data_source: other_source, table_name: "other")

      patch data_source_data_table_path(source, foreign_table),
            params: { data_table: { selected_for_ingestion: true } }

      expect(response).to have_http_status(:not_found)
      expect(foreign_table.reload).not_to be_selected_for_ingestion
    end
  end
end
