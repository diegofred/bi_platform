require "rails_helper"

RSpec.describe "Dimensions", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  before do
    create(:membership, organization: organization, user: analyst, role: "analyst")
    sign_in analyst
  end

  describe "GET /datasets/:dataset_id/dimensions" do
    it "lists the dataset's dimensions as JSON" do
      dimension = create(:dimension, dataset: dataset, name: "Product Name")

      get dataset_dimensions_path(dataset), as: :json

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Product Name")
      expect(response.body).to include(dimension.field_name)
    end
  end

  describe "POST /datasets/:dataset_id/dimensions" do
    let(:valid_params) do
      { dimension: { name: "Product Name", field_name: "name", data_type: "string" } }
    end

    it "creates a dimension in the current organization's dataset" do
      expect { post dataset_dimensions_path(dataset), params: valid_params }
        .to change { dataset.dimensions.count }.by(1)

      expect(response).to redirect_to(dataset_path(dataset, section: "dimensions", anchor: "dimensions"))
    end

    it "ignores a forged organization_id (tenant comes from Current, plan §6.3)" do
      other_org = create(:organization)

      expect do
        post dataset_dimensions_path(dataset), params: valid_params.merge(organization_id: other_org.id)
      end.to change { dataset.reload.dimensions.count }.by(1)

      expect(Dimension.order(:created_at).last.organization_id).to eq(organization.id)
    end

    it "re-renders a safe validation error for a nonexistent field (no internals echoed)" do
      post dataset_dimensions_path(dataset), as: :json,
           params: { dimension: { name: "Bad", field_name: "id; DROP TABLE dimensions", data_type: "number" } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("does not exist in the dataset schema")
      expect(response.body).not_to include("ActiveRecord")
      expect(response.body).not_to include("PG::")
    end

    it "denies a viewer (role gating enforced server-side)" do
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      expect { post dataset_dimensions_path(dataset), params: valid_params }
        .not_to change(Dimension, :count)
      expect(response).to redirect_to(root_path)
    end
  end

  describe "PATCH /datasets/:dataset_id/dimensions/:id" do
    let(:dimension) { create(:dimension, dataset: dataset) }

    it "updates the dimension" do
      patch dataset_dimension_path(dataset, dimension),
            params: { dimension: { name: "Renamed", position: 3 } }

      expect(dimension.reload.name).to eq("Renamed")
      expect(dimension.position).to eq(3)
    end

    it "returns JSON validation errors for an invalid update" do
      patch dataset_dimension_path(dataset, dimension), as: :json,
            params: { dimension: { field_name: "missing_field" } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("does not exist in the dataset schema")
    end
  end

  describe "DELETE /datasets/:dataset_id/dimensions/:id" do
    it "removes the dimension" do
      dimension = create(:dimension, dataset: dataset)

      expect { delete dataset_dimension_path(dataset, dimension) }
        .to change(Dimension, :count).by(-1)
    end
  end

  describe "cross-tenant access (plan §19.2)" do
    let(:foreign_dataset) { create(:dataset, :with_items_schema) }
    let!(:foreign_dimension) { create(:dimension, dataset: foreign_dataset) }

    it "404s a foreign dataset's dimension collection" do
      get dataset_dimensions_path(foreign_dataset)

      expect(response).to have_http_status(:not_found)
    end

    it "404s a foreign dimension on update and leaves it unchanged" do
      original = foreign_dimension.attributes

      patch dataset_dimension_path(foreign_dataset, foreign_dimension),
            params: { dimension: { name: "Stolen" } }

      expect(response).to have_http_status(:not_found)
      expect(foreign_dimension.reload.attributes).to eq(original)
    end

    it "404s a foreign dimension on delete" do
      expect { delete dataset_dimension_path(foreign_dataset, foreign_dimension) }
        .not_to change(Dimension, :count)
      expect(response).to have_http_status(:not_found)
    end

    it "cannot create a dimension on a foreign dataset" do
      expect do
        post dataset_dimensions_path(foreign_dataset),
             params: { dimension: { name: "Intruder", field_name: "name", data_type: "string" } }
      end.not_to change(Dimension, :count)
      expect(response).to have_http_status(:not_found)
    end
  end
end
