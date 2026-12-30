require 'rails_helper'

RSpec.describe "Sessions", type: :request do
  let(:user) { create(:user, email_address: "login@example.com", password: "s3cret-pw") }

  describe "POST /session" do
    it "signs in with valid credentials and starts a session" do
      user # create

      post session_path, params: { email_address: "login@example.com", password: "s3cret-pw" }

      # User-onboarding: a user without an organization membership is routed
      # to the organization-creation surface instead of the overview.
      expect(response).to redirect_to(new_organization_path)
      expect(user.sessions.count).to eq(1)
      follow_redirect!
      expect(response.body).to include("Create an organization")
      expect(response.body).to include("login@example.com")
    end

    it "rejects invalid credentials with a generic message (no user enumeration)" do
      user # create

      post session_path, params: { email_address: "login@example.com", password: "wrong-pw" }

      expect(response).to redirect_to(new_session_path)
      follow_redirect!
      expect(response.body).to include("Try another email address or password.")
      expect(user.sessions.count).to eq(0)
    end

    it "rejects an unknown email with the same generic message" do
      post session_path, params: { email_address: "ghost@example.com", password: "whatever" }

      expect(response).to redirect_to(new_session_path)
      follow_redirect!
      expect(response.body).to include("Try another email address or password.")
    end
  end

  describe "DELETE /session" do
    it "invalidates the session and the cookie" do
      user # create
      sign_in user

      delete session_path

      expect(response).to redirect_to(new_session_path)
      expect(user.sessions.count).to eq(0)
      expect(response.headers["Set-Cookie"]).to include("session_id=")
    end
  end
end
