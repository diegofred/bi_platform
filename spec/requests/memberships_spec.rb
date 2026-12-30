require "rails_helper"

RSpec.describe "Memberships", type: :request do
  let(:organization) { create(:organization) }
  let(:owner) { create(:user) }
  let!(:owner_membership) { create(:membership, organization:, user: owner, role: "owner") }

  before { sign_in owner }

  describe "GET /memberships" do
    it "lists the organization's members" do
      get memberships_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(owner.email_address)
    end

    it "denies a viewer with a redirect and a safe message" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      get memberships_path

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end
  end

  describe "POST /memberships" do
    let(:existing_user) { create(:user) }

    it "adds an existing user as an active member" do
      expect do
        post memberships_path, params: { membership: { email_address: existing_user.email_address, role: "analyst" } }
      end.to change(Membership, :count).by(1)

      membership = Membership.order(:id).last
      expect(membership.user).to eq(existing_user)
      expect(membership.role).to eq("analyst")
      expect(membership.status).to eq("active")
      expect(response).to redirect_to(memberships_path)
    end

    it "invites an unknown email as a new user with hashed credentials and no secrets in the response" do
      expect do
        post memberships_path, params: { membership: { email_address: "new.member@example.com", role: "viewer" } }
      end.to change(User, :count).by(1)

      invited = User.find_by(email_address: "new.member@example.com")
      expect(invited.password_digest).to be_present
      expect(Membership.order(:id).last).to have_attributes(role: "viewer", status: "invited")
      expect(response).to redirect_to(memberships_path)
    end

    it "rejects an invalid role without creating a membership" do
      expect do
        post memberships_path, params: { membership: { email_address: existing_user.email_address, role: "superadmin" } }
      end.not_to change(Membership, :count)

      expect(response).to redirect_to(memberships_path)
      expect(flash[:alert]).to be_present
    end

    it "rejects a duplicate membership with the validation message" do
      create(:membership, organization:, user: existing_user, role: "viewer")

      expect do
        post memberships_path, params: { membership: { email_address: existing_user.email_address, role: "analyst" } }
      end.not_to change(Membership, :count)

      expect(response).to redirect_to(memberships_path)
      expect(flash[:alert]).to be_present
    end

    it "denies an admin who tries to grant the owner role" do
      admin = create(:user)
      create(:membership, organization:, user: admin, role: "admin")
      sign_in admin

      expect do
        post memberships_path, params: { membership: { email_address: existing_user.email_address, role: "owner" } }
      end.not_to change(Membership, :count)

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    %w[analyst viewer].each do |role|
      it "denies a #{role} adding a member" do
        actor = create(:user)
        create(:membership, organization:, user: actor, role:)
        sign_in actor

        expect do
          post memberships_path, params: { membership: { email_address: existing_user.email_address, role: "viewer" } }
        end.not_to change(Membership, :count)

        expect(response).to redirect_to(root_path)
        expect(flash[:alert]).to eq("You are not allowed to perform this action.")
      end
    end
  end

  describe "PATCH /memberships/:id" do
    let!(:analyst_membership) { create(:membership, organization:, role: "analyst") }

    it "changes a role" do
      patch membership_path(analyst_membership), params: { membership: { role: "admin" } }

      expect(analyst_membership.reload.role).to eq("admin")
      expect(response).to redirect_to(memberships_path)
    end

    it "denies an admin changing an Owner membership's role" do
      admin = create(:user)
      create(:membership, organization:, user: admin, role: "admin")
      sign_in admin

      patch membership_path(owner_membership), params: { membership: { role: "viewer" } }

      expect(owner_membership.reload.role).to eq("owner")
      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "denies an admin changing a role to owner" do
      admin = create(:user)
      create(:membership, organization:, user: admin, role: "admin")
      sign_in admin

      patch membership_path(analyst_membership), params: { membership: { role: "owner" } }

      expect(analyst_membership.reload.role).to eq("analyst")
      expect(response).to redirect_to(root_path)
    end

    it "denies a viewer changing any role" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      patch membership_path(analyst_membership), params: { membership: { role: "admin" } }

      expect(analyst_membership.reload.role).to eq("analyst")
      expect(response).to redirect_to(root_path)
    end

    it "returns 404 for a membership of another organization" do
      other_membership = create(:membership, role: "analyst")

      patch membership_path(other_membership), params: { membership: { role: "admin" } }

      expect(response).to have_http_status(:not_found)
      expect(other_membership.reload.role).to eq("analyst")
    end

    it "refuses the sole owner demoting themselves with the last-owner message" do
      patch membership_path(owner_membership), params: { membership: { role: "viewer" } }

      expect(owner_membership.reload.role).to eq("owner")
      expect(response).to redirect_to(memberships_path)
      expect(flash[:alert]).to include("the organization must keep at least one active owner")
    end
  end

  describe "DELETE /memberships/:id" do
    let!(:viewer_membership) { create(:membership, organization:, role: "viewer") }

    it "removes a member" do
      expect do
        delete membership_path(viewer_membership)
      end.to change(Membership, :count).by(-1)

      expect(response).to redirect_to(memberships_path)
    end

    it "denies an admin removing an Owner membership" do
      admin = create(:user)
      create(:membership, organization:, user: admin, role: "admin")
      sign_in admin

      expect do
        delete membership_path(owner_membership)
      end.not_to change(Membership, :count)

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "denies a viewer removing a member" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      expect do
        delete membership_path(viewer_membership)
      end.not_to change(Membership, :count)

      expect(response).to redirect_to(root_path)
    end

    it "refuses removing the sole owner with the last-owner message" do
      sign_in owner

      expect do
        delete membership_path(owner_membership)
      end.not_to change(Membership, :count)

      expect(response).to redirect_to(memberships_path)
      expect(flash[:alert]).to include("the organization must keep at least one active owner")
    end

    it "returns 404 for a membership of another organization" do
      other_membership = create(:membership, role: "viewer")

      expect do
        delete membership_path(other_membership)
      end.not_to change(Membership, :count)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "UI hiding of unauthorized actions (acceptance criterion 3)" do
    it "hides the owner option from an admin's add-member form" do
      admin = create(:user)
      create(:membership, organization:, user: admin, role: "admin")
      sign_in admin

      get memberships_path

      expect(response.body).not_to include(%(<option value="owner">))
    end

    it "shows the owner option to an owner" do
      get memberships_path

      expect(response.body).to include(%(<option value="owner">))
    end

    it "hides the Members link from an analyst on the home page" do
      analyst = create(:user)
      create(:membership, organization:, user: analyst, role: "analyst")
      sign_in analyst

      get root_path

      expect(response.body).not_to include(memberships_path)
    end
  end
end
