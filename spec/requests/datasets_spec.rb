require "rails_helper"

RSpec.describe "Datasets", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:table) do
    create(:data_table, data_source: create(:data_source, organization: organization),
                        table_name: "connector_items")
  end

  before do
    create(:membership, organization:, user: analyst, role: "analyst")
    sign_in analyst
  end

  describe "GET /datasets" do
    it "lists the organization's datasets" do
      create(:dataset, organization: organization, name: "Sales")

      get datasets_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Sales")
    end

    it "renders the empty state" do
      get datasets_path

      expect(response).to have_http_status(:ok)
    end
  end

  describe "POST /datasets" do
    let(:valid_params) do
      { dataset: { name: "Sales", description: "Sales data",
                   definition_json: { source_tables: [ table.id ] }.to_json } }
    end

    it "creates a dataset with version 1 attributed to the creator (S-01 AC 1)" do
      expect { post datasets_path, params: valid_params }.to change(Dataset, :count).by(1)

      dataset = Dataset.order(:created_at).last
      expect(dataset.current_version).to eq(1)
      expect(dataset.dataset_versions.sole.created_by).to eq(analyst)
      expect(response).to redirect_to(dataset_path(dataset))
    end

    it "re-renders with a safe error for an invalid definition" do
      post datasets_path, params: { dataset: { name: "Bad", definition_json: "{nope" } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Definition must be valid JSON.")
    end

    it "rejects a definition referencing another organization's table" do
      foreign_table = create(:data_table)

      expect do
        post datasets_path, params: { dataset: { name: "Bad",
                                                 definition_json: { source_tables: [ foreign_table.id ] }.to_json } }
      end.not_to change(Dataset, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("references a table outside this organization")
    end

    it "denies a viewer (S-01 AC 4)" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      expect { post datasets_path, params: valid_params }.not_to change(Dataset, :count)
      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "ignores a forged organization_id (tenant comes from Current)" do
      other_org = create(:organization)

      expect { post datasets_path, params: valid_params.merge(organization_id: other_org.id) }
        .to change { Dataset.where(organization_id: organization.id).count }.by(1)
    end
  end

  describe "GET /datasets/:id" do
    it "shows the dataset with its definition and versions" do
      dataset = create(:dataset, organization: organization, name: "Sales",
                                 definition: { "source_tables" => [ table.id ] })

      get dataset_path(dataset)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Sales")
      expect(response.body).to include("connector_items")
      expect(response.body).to include("source_tables")
    end

    it "returns 404 for a dataset of another organization" do
      foreign = create(:dataset)

      get dataset_path(foreign)

      expect(response).to have_http_status(:not_found)
    end

    it "returns JSON on format json" do
      dataset = create(:dataset, organization: organization, name: "Sales")

      get dataset_path(dataset, format: :json)

      expect(response.parsed_body).to include("name" => "Sales", "current_version" => 1)
    end
  end

  describe "PATCH /datasets/:id" do
    let!(:dataset) { create(:dataset, organization: organization, name: "Sales") }

    it "bumps the version when the definition changes (S-01 AC 2)" do
      patch dataset_path(dataset),
            params: { dataset: { definition_json: { source_tables: [ table.id ] }.to_json } }

      expect(dataset.reload.current_version).to eq(2)
      expect(dataset.dataset_versions.count).to eq(2)
      expect(response).to redirect_to(dataset_path(dataset))
    end

    it "does not bump the version when only the description changes" do
      patch dataset_path(dataset), params: { dataset: { description: "just text" } }

      expect(dataset.reload.current_version).to eq(1)
      expect(dataset.dataset_versions.count).to eq(1)
    end

    it "re-renders with a safe error when the new definition is invalid" do
      patch dataset_path(dataset), params: { dataset: { definition_json: "{nope" } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(dataset.reload.definition).to eq({})
    end

    it "denies a viewer" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      patch dataset_path(dataset), params: { dataset: { name: "Hacked" } }

      expect(dataset.reload.name).to eq("Sales")
      expect(response).to redirect_to(root_path)
    end
  end

  describe "materialization on save (S-04 recorded default)" do
    it "enqueues MaterializeDatasetJob on create with source tables" do
      expect { post datasets_path, params: { dataset: { name: "Sales",
                                                        definition_json: { source_tables: [ table.id ] }.to_json } } }
        .to have_enqueued_job(MaterializeDatasetJob)
    end

    it "does not enqueue for a definition without source tables" do
      expect { post datasets_path, params: { dataset: { name: "Empty" } } }
        .not_to have_enqueued_job(MaterializeDatasetJob)
    end

    it "enqueues re-materialization when the definition changes" do
      dataset = create(:dataset, organization: organization, name: "Sales")

      expect { patch dataset_path(dataset),
                     params: { dataset: { definition_json: { source_tables: [ table.id ] }.to_json } } }
        .to have_enqueued_job(MaterializeDatasetJob)
    end

    it "does not enqueue when only the description changes" do
      dataset = create(:dataset, organization: organization, name: "Sales")

      expect { patch dataset_path(dataset), params: { dataset: { description: "text" } } }
        .not_to have_enqueued_job(MaterializeDatasetJob)
    end

    it "does not enqueue for a view dataset" do
      expect { post datasets_path, params: { dataset: { name: "Live",
                                                        materialization_strategy: "view",
                                                        definition_json: { source_tables: [ table.id ] }.to_json } } }
        .not_to have_enqueued_job(MaterializeDatasetJob)
    end
  end

  describe "DELETE /datasets/:id" do
    it "deletes the dataset and its versions" do
      dataset = create(:dataset, organization: organization)
      create(:dataset_version, dataset: dataset, organization: organization)

      expect { delete dataset_path(dataset) }.to change(Dataset, :count).by(-1)
      expect(DatasetVersion.where(dataset_id: dataset.id)).to be_empty
      expect(response).to redirect_to(datasets_path)
    end
  end

  describe "guided builder: source_table_ids (S-05)" do
    it "builds the definition from the selected tables" do
      expect { post datasets_path, params: { dataset: { name: "Guided", source_table_ids: [ table.id ] } } }
        .to change(Dataset, :count).by(1)

      dataset = Dataset.order(:created_at).last
      expect(dataset.definition).to eq("source_tables" => [ table.id ])
    end

    it "clears the definition when no table is selected" do
      dataset = create(:dataset, organization: organization, definition: { "source_tables" => [ table.id ] })

      patch dataset_path(dataset), params: { dataset: { source_table_ids: [ "" ] } }

      expect(dataset.reload.definition).to eq({})
    end

    it "rejects a selected table of another organization" do
      foreign_table = create(:data_table)

      post datasets_path, params: { dataset: { name: "Bad", source_table_ids: [ foreign_table.id ] } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("references a table outside this organization")
    end
  end

  describe "POST /datasets/:id/preview (S-05)" do
    let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

    def quoted_table
      Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")
    end

    before do
      Ingestion::SchemaManager.ensure_schemas!
      ActiveRecord::Base.connection.execute(
        "CREATE TABLE #{quoted_table} (id integer, name text, amount integer, active boolean, updated_at timestamp)"
      )
      ActiveRecord::Base.connection.execute(
        "INSERT INTO #{quoted_table} (id, name, amount, active, updated_at) VALUES " \
        "(1, 'item 1', 10, true, '2026-01-01 00:00:00'), (2, 'item 2', 20, true, '2026-01-01 00:01:00')"
      )
    end

    after { ActiveRecord::Base.connection.execute("DROP TABLE IF EXISTS #{quoted_table}") }

    it "returns sample rows from the materialized table, tenant-scoped" do
      post preview_dataset_path(dataset, format: :json)

      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body["columns"]).to eq(%w[id name amount active updated_at])
      expect(body["rows"].first).to include("name" => "item 1")
      expect(body["limit"]).to eq(20)
    end

    it "caps the requested limit" do
      post preview_dataset_path(dataset, format: :json), params: { limit: 1000 }

      expect(response.parsed_body["limit"]).to eq(100)
    end

    it "renders the preview panel on the show page (html)" do
      post preview_dataset_path(dataset)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("item 1")
    end

    it "fails safely when the dataset was never materialized" do
      ActiveRecord::Base.connection.execute("DROP TABLE IF EXISTS #{quoted_table}")

      post preview_dataset_path(dataset, format: :json)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to include("not been materialized yet")
    end

    it "returns 404 for a dataset of another organization" do
      foreign = create(:dataset, :with_items_schema)

      post preview_dataset_path(foreign)

      expect(response).to have_http_status(:not_found)
    end

    it "denies a viewer server-side" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      post preview_dataset_path(dataset)

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end
  end

  describe "POST /datasets/:id/validate (S-05)" do
    let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

    it "reports a valid model" do
      create(:dimension, dataset: dataset, name: "Product", field_name: "name", data_type: "string")
      create(:metric, dataset: dataset, name: "Total", field_name: "amount", aggregation: "SUM")

      post validate_dataset_path(dataset, format: :json)

      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body["valid"]).to be(true)
      expect(body["dimensions"].sole["errors"]).to be_empty
      expect(body["metrics"].sole["errors"]).to be_empty
    end

    it "reports field errors for a stale dimension" do
      create(:dimension, dataset: dataset, name: "Product", field_name: "name", data_type: "string")
      other_table = create(:data_table, data_source: create(:data_source, organization: organization),
                                        table_name: "connector_other",
                                        columns_metadata: [ { "name" => "other_id", "type" => "integer",
                                                              "nullable" => false } ])
      dataset.update!(definition: { "source_tables" => [ other_table.id ] })

      post validate_dataset_path(dataset, format: :json)

      body = response.parsed_body
      expect(body["valid"]).to be(false)
      expect(body["dimensions"].sole["errors"].join).to include('references the field "name"')
    end

    it "renders the validation panel on the show page (html)" do
      post validate_dataset_path(dataset)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("The dataset model is valid")
    end

    it "returns 404 for a dataset of another organization" do
      foreign = create(:dataset, :with_items_schema)

      post validate_dataset_path(foreign)

      expect(response).to have_http_status(:not_found)
    end

    it "denies a viewer server-side" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      post validate_dataset_path(dataset)

      expect(response).to redirect_to(root_path)
    end
  end
end
