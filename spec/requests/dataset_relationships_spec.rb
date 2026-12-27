require "rails_helper"

RSpec.describe "Dataset relationships", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let!(:dataset) { create(:dataset, :with_items_schema, organization: organization, name: "Sales") }
  let!(:related) { create(:dataset, :with_items_schema, organization: organization, name: "Products") }

  before do
    create(:membership, organization:, user: analyst, role: "analyst")
    sign_in analyst
  end

  describe "POST /datasets/:dataset_id/dataset_relationships" do
    let(:valid_params) do
      { dataset_relationship: { related_dataset_id: related.id, cardinality: "many_to_one",
                                relationship_type: "foreign_key", source_key: "id", target_key: "id" } }
    end

    it "creates an active relationship between two datasets of the organization" do
      expect { post dataset_dataset_relationships_path(dataset), params: valid_params }
        .to change(DatasetRelationship, :count).by(1)

      relationship = DatasetRelationship.last
      expect(relationship.status).to eq("active")
      expect(relationship.organization_id).to eq(organization.id)
      expect(response).to redirect_to(dataset_path(dataset, section: "relationships", anchor: "relationships"))
      expect(flash[:notice]).to eq("Relationship added.")
    end

    it "renders the model's validation errors safely for a bad key" do
      post dataset_dataset_relationships_path(dataset),
           params: valid_params.deep_merge(dataset_relationship: { target_key: "missing_key" })

      expect(DatasetRelationship.count).to eq(0)
      expect(response).to redirect_to(dataset_path(dataset, section: "relationships", anchor: "relationships"))
      expect(flash[:alert]).to include("missing_key")
      expect(flash[:alert]).not_to include("SELECT")
    end

    it "rejects a related dataset of another organization (tenant rule)" do
      foreign = create(:dataset, :with_items_schema)

      post dataset_dataset_relationships_path(dataset),
           params: valid_params.merge(dataset_relationship: { related_dataset_id: foreign.id })

      expect(DatasetRelationship.count).to eq(0)
      expect(flash[:alert]).to include("another organization")
    end

    it "denies a viewer server-side" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      expect { post dataset_dataset_relationships_path(dataset), params: valid_params }
        .not_to change(DatasetRelationship, :count)
      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "returns 404 for a dataset of another organization" do
      foreign = create(:dataset, :with_items_schema)

      expect { post dataset_dataset_relationships_path(foreign), params: valid_params }
        .not_to change(DatasetRelationship, :count)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "DELETE /datasets/:dataset_id/dataset_relationships/:id" do
    it "removes the relationship" do
      relationship = create(:dataset_relationship, dataset: dataset, related_dataset: related)

      expect { delete dataset_dataset_relationship_path(dataset, relationship) }
        .to change(DatasetRelationship, :count).by(-1)
      expect(response).to redirect_to(dataset_path(dataset, section: "relationships", anchor: "relationships"))
    end

    it "returns 404 for another organization's relationship" do
      foreign_relationship = create(:dataset_relationship)

      expect { delete dataset_dataset_relationship_path(dataset, foreign_relationship) }
        .not_to change(DatasetRelationship, :count)
      expect(response).to have_http_status(:not_found)
    end

    it "denies a viewer server-side" do
      relationship = create(:dataset_relationship, dataset: dataset, related_dataset: related)
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      expect { delete dataset_dataset_relationship_path(dataset, relationship) }
        .not_to change(DatasetRelationship, :count)
      expect(response).to redirect_to(root_path)
    end
  end
end
