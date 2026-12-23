require 'rails_helper'

RSpec.describe "Tenant context", type: :request do
  let(:user)  { create(:user) }
  let(:org_a) { create(:organization, name: "Org A") }
  let(:org_b) { create(:organization, name: "Org B") }
  let(:org_c) { create(:organization, name: "Org C") }

  before do
    create(:membership, organization: org_a, user: user, role: "analyst")
    create(:membership, organization: org_b, user: user, role: "viewer")
  end

  after { Current.reset }

  describe "GET /tenant_context" do
    it "redirects unauthenticated visitors to login" do
      get tenant_context_path

      expect(response).to redirect_to(new_session_path)
    end

    it "resolves the default organization from the user's own memberships" do
      sign_in user

      get tenant_context_path

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq("organization_id" => org_a.id)
    end

    it "returns no organization for a user without memberships" do
      sign_in create(:user, email_address: "memberless@example.com")

      get tenant_context_path

      expect(response.parsed_body).to eq("organization_id" => nil)
    end

    it "ignores a forged organization_id param" do
      sign_in user

      get tenant_context_path, params: { organization_id: org_c.id }

      expect(response.parsed_body).to eq("organization_id" => org_a.id)
    end

    it "ignores a forged organization_id cookie" do
      sign_in user
      cookies[:organization_id] = org_c.id

      get tenant_context_path

      expect(response.parsed_body).to eq("organization_id" => org_a.id)
    end

    it "ignores a forged X-Organization-Id header" do
      sign_in user

      get tenant_context_path, headers: { "X-Organization-Id" => org_c.id.to_s }

      expect(response.parsed_body).to eq("organization_id" => org_a.id)
    end
  end

  describe "POST /tenant_context" do
    it "switches to another organization via a server-validated membership" do
      sign_in user

      post tenant_context_path, params: { organization_id: org_b.id }

      expect(response).to redirect_to(root_path)

      get tenant_context_path
      expect(response.parsed_body).to eq("organization_id" => org_b.id)
    end

    it "refuses an organization the user is not a member of and keeps the context" do
      sign_in user

      post tenant_context_path, params: { organization_id: org_c.id }

      expect(response).to have_http_status(:forbidden)

      get tenant_context_path
      expect(response.parsed_body).to eq("organization_id" => org_a.id)
    end

    it "refuses an unknown organization id" do
      sign_in user

      post tenant_context_path, params: { organization_id: 999_999 }

      expect(response).to have_http_status(:not_found)

      get tenant_context_path
      expect(response.parsed_body).to eq("organization_id" => org_a.id)
    end

    it "refuses an organization whose membership is disabled" do
      user.memberships.find_by(organization: org_b).update!(status: "disabled")
      sign_in user

      post tenant_context_path, params: { organization_id: org_b.id }

      expect(response).to have_http_status(:forbidden)

      get tenant_context_path
      expect(response.parsed_body).to eq("organization_id" => org_a.id)
    end
  end

  describe "scoped(model)" do
    it "filters tenant-owned records by Current.organization and fails closed" do
      other_user = create(:user, email_address: "other@example.com")
      create(:membership, organization: org_a, user: other_user)
      create(:membership, organization: org_b, user: other_user)
      context_controller = Class.new(ApplicationController).new

      Current.organization = org_a
      expect(context_controller.send(:scoped, Membership)).to match_array(
        Membership.where(organization: org_a)
      )

      Current.organization = nil
      expect(context_controller.send(:scoped, Membership)).to be_empty
    end
  end

  describe "background job re-resolution" do
    it "re-resolves the organization server-side from an explicit id" do
      seen = nil
      job_class = Class.new(ApplicationJob) do
        define_method(:perform) do |organization_id|
          Current.organization = TenantContext.resolve_organization!(organization_id)
          seen = Current.organization
        end
      end

      job_class.new.perform(org_b.id)
      expect(seen).to eq(org_b)

      expect { job_class.new.perform(999_999) }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end
end
