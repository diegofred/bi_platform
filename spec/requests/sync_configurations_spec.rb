require "rails_helper"

# I-01 — request specs for the per-table sync strategy configuration
# (plan §7.2). Role-gated (Analyst+; Viewers denied) and tenant-isolated:
# both the source and the table are resolved through Current.organization.
RSpec.describe "Sync configurations", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:source) { create(:data_source, organization:, name: "Sales DB") }
  let!(:table) do
    create(:data_table, data_source: source, table_name: "connector_items",
                        columns_metadata: [
                          { "name" => "id", "type" => "integer", "nullable" => false },
                          { "name" => "updated_at", "type" => "timestamp", "nullable" => false }
                        ])
  end

  before do
    create(:membership, organization:, user: analyst, role: "analyst")
    sign_in analyst
  end

  describe "GET /data_sources/:id/data_tables/:id/sync_configuration/edit" do
    it "renders the form with the current strategy and columns (AC 2)" do
      get edit_data_source_data_table_sync_configuration_path(source, table)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("connector_items")
      expect(response.body).to include("Full refresh")
      expect(response.body).to include("Incremental")
      expect(response.body).to include("updated_at")
    end

    it "denies a viewer (AC 3)" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      get edit_data_source_data_table_sync_configuration_path(source, table)

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "returns 404 for a table of another organization (AC 3)" do
      foreign_source = create(:data_source)
      foreign_table = create(:data_table, data_source: foreign_source, table_name: "connector_items")

      get edit_data_source_data_table_sync_configuration_path(foreign_source, foreign_table)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "PATCH /data_sources/:id/data_tables/:id/sync_configuration" do
    it "persists an incremental strategy with a valid cursor column (AC 1, AC 2)" do
      patch data_source_data_table_sync_configuration_path(source, table),
            params: { data_table: { sync_strategy: "incremental",
                                    sync_configuration: { cursor_column: "updated_at" },
                                    primary_key_metadata: [ "id" ] } }

      expect(response).to redirect_to(data_source_data_tables_path(source))
      expect(table.reload).to have_attributes(
        sync_strategy: "incremental",
        cursor_column: "updated_at",
        primary_key_metadata: [ "id" ]
      )
    end

    it "persists full refresh and clears the cursor (AC 2)" do
      table.update!(sync_strategy: "incremental", sync_configuration: { "cursor_column" => "updated_at" })

      patch data_source_data_table_sync_configuration_path(source, table),
            params: { data_table: { sync_strategy: "full_refresh",
                                    sync_configuration: { cursor_column: "" },
                                    primary_key_metadata: [] } }

      expect(response).to redirect_to(data_source_data_tables_path(source))
      expect(table.reload).to have_attributes(sync_strategy: "full_refresh",
                                              cursor_column: nil,
                                              primary_key_metadata: [])
    end

    it "rejects an invalid cursor column with a clear error and keeps the stored config (AC 1)" do
      patch data_source_data_table_sync_configuration_path(source, table),
            params: { data_table: { sync_strategy: "incremental",
                                    sync_configuration: { cursor_column: "not_a_column" } } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("not_a_column")
      expect(table.reload.sync_strategy).to eq("full_refresh")
    end

    it "rejects incremental without a cursor column with a clear error (AC 1)" do
      patch data_source_data_table_sync_configuration_path(source, table),
            params: { data_table: { sync_strategy: "incremental",
                                    sync_configuration: { cursor_column: "" } } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("cursor column")
      expect(table.reload.sync_strategy).to eq("full_refresh")
    end

    it "rejects a cursor column submitted for full refresh (AC 2)" do
      patch data_source_data_table_sync_configuration_path(source, table),
            params: { data_table: { sync_strategy: "full_refresh",
                                    sync_configuration: { cursor_column: "updated_at" } } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("must not include a cursor column")
    end

    it "denies a viewer server-side (AC 3)" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      patch data_source_data_table_sync_configuration_path(source, table),
            params: { data_table: { sync_strategy: "incremental",
                                    sync_configuration: { cursor_column: "updated_at" } } }

      expect(table.reload.sync_strategy).to eq("full_refresh")
      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "returns 404 for a table of another organization (AC 3)" do
      foreign_source = create(:data_source)
      foreign_table = create(:data_table, data_source: foreign_source, table_name: "connector_items")

      patch data_source_data_table_sync_configuration_path(foreign_source, foreign_table),
            params: { data_table: { sync_strategy: "incremental",
                                    sync_configuration: { cursor_column: "updated_at" } } }

      expect(response).to have_http_status(:not_found)
      expect(foreign_table.reload.sync_strategy).to eq("full_refresh")
    end
  end
end
