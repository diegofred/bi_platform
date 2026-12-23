require 'rails_helper'

RSpec.describe "Organizations", type: :request do
  describe "GET /organizations/new" do
    it "requires authentication" do
      get new_organization_path

      expect(response).to redirect_to(new_session_path)
    end

    it "renders the creation form for a signed-in user" do
      sign_in create(:user)

      get new_organization_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Create an organization")
    end
  end

  describe "POST /organizations" do
    it "creates the organization and makes the creator an Owner automatically" do
      user = create(:user)
      sign_in user

      expect do
        post organizations_path, params: { organization: { name: "Acme Analytics" } }
      end.to change(Organization, :count).by(1)
        .and change(Membership, :count).by(1)

      organization = Organization.sole
      expect(organization.name).to eq("Acme Analytics")
      expect(organization.slug).to eq("acme-analytics")

      membership = organization.memberships.sole
      expect(membership.user).to eq(user)
      expect(membership).to be_owner
      expect(response).to redirect_to(root_path)
    end

    it "rejects an invalid name without creating records" do
      sign_in create(:user)

      expect do
        post organizations_path, params: { organization: { name: "" } }
      end.not_to change(Organization, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(Membership.count).to eq(0)
    end

    it "uniquifies the slug when another organization has the same name" do
      create(:organization, name: "Acme")
      sign_in create(:user)

      post organizations_path, params: { organization: { name: "Acme" } }

      expect(Organization.where(name: "Acme").count).to eq(2)
      expect(Organization.order(:created_at).last.slug).to eq("acme-2")
    end
  end
end
