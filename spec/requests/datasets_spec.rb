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
end
