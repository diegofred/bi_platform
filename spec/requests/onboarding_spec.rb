require "rails_helper"

# No-organization onboarding (user-onboarding): a signed-in user without an
# active organization membership is guided to the organization-creation
# surface after authentication (never routed into a policy denial by a
# stale return URL), and the overview presents the next step as a visible
# action. Users with a membership keep the previous destination behavior.
RSpec.describe "No-organization onboarding", type: :request do
  describe "POST /registration with a stale return URL" do
    let(:params) do
      { user: { email_address: "onboard@example.com", password: "s3cret-pw",
                password_confirmation: "s3cret-pw" } }
    end

    it "lands on the organization-creation surface, not a policy denial" do
      # Visiting a protected page while signed out stores the return URL.
      get reports_path
      expect(response).to redirect_to(new_session_path)

      post registration_path, params: params
      user = User.find_by(email_address: "onboard@example.com")
      expect(user).to be_present
      expect(user.memberships.active).to be_empty

      expect(response).to redirect_to(new_organization_path)
    end
  end

  describe "POST /session for a user with no membership" do
    it "routes to the organization-creation surface" do
      user = create(:user)

      post session_path, params: { email_address: user.email_address, password: user.password }

      expect(response).to redirect_to(new_organization_path)
    end
  end

  describe "POST /session for a user with a membership (unchanged behavior)" do
    it "keeps the previous destination (root)" do
      user = create(:user)
      create(:membership, organization: create(:organization), user: user, role: "owner")

      post session_path, params: { email_address: user.email_address, password: user.password }

      expect(response).to redirect_to(root_path)
    end
  end

  describe "GET / for a signed-in user without an organization" do
    it "presents the create-organization action instead of a dead end" do
      user = create(:user)
      sign_in user

      get root_path

      expect(response.body).to include("Create an organization")
      expect(response.body).to include(new_organization_path)
    end
  end

  describe "POST /organizations for a no-org user" do
    it "grants an owner membership and lands on the scoped overview" do
      user = create(:user)
      post session_path, params: { email_address: user.email_address, password: user.password }

      post organizations_path, params: { organization: { name: "Onboard Org" } }

      membership = user.memberships.active.last
      expect(membership.role).to eq("owner")
      expect(membership.organization.name).to eq("Onboard Org")

      get root_path
      expect(response.body).to include("Onboard Org")
    end
  end
end
