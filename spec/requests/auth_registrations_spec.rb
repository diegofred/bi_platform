require 'rails_helper'

RSpec.describe "Registrations", type: :request do
  describe "POST /registration" do
    let(:valid_params) do
      { user: { email_address: "new@example.com", password: "s3cret-pw",
                password_confirmation: "s3cret-pw" } }
    end

    it "creates the user, stores a hashed password and signs the visitor in" do
      expect do
        post registration_path, params: valid_params
      end.to change(User, :count).by(1)

      user = User.find_by(email_address: "new@example.com")
      expect(user).to be_present
      expect(user.password_digest).to be_present
      expect(user.password_digest).not_to include("s3cret-pw")
      expect(user.authenticate("s3cret-pw")).to eq(user)

      # User-onboarding: a new user without an organization membership is
      # routed to the organization-creation surface (not a stale return URL).
      expect(response).to redirect_to(new_organization_path)
      follow_redirect!
      expect(response.body).to include("Create an organization")
    end

    it "rejects mismatched password confirmation without creating a user" do
      params = valid_params.merge(user: valid_params[:user].merge(password_confirmation: "other"))
      expect do
        post registration_path, params: params
      end.not_to change(User, :count)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("doesn&#39;t match Password")
    end

    it "rejects a password shorter than 8 characters" do
      params = valid_params.merge(user: valid_params[:user].merge(password: "short", password_confirmation: "short"))
      expect do
        post registration_path, params: params
      end.not_to change(User, :count)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("too short")
    end

    it "rejects a duplicate email address" do
      create(:user, email_address: "new@example.com")

      expect do
        post registration_path, params: valid_params
      end.not_to change(User, :count)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("taken")
    end
  end

  describe "GET /registration/new" do
    it "renders the sign-up form for visitors" do
      get new_registration_path
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Create your account")
    end

    it "links back to the sign-in page" do
      get new_registration_path
      expect(response.body).to include(new_session_path)
    end
  end
end
