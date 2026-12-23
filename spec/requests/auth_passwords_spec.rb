require 'rails_helper'

RSpec.describe "Passwords", type: :request do
  let(:user) { create(:user, email_address: "reset@example.com", password: "old-pw-123") }

  describe "POST /passwords" do
    it "emails reset instructions for an existing address" do
      user
      expect do
        post passwords_path, params: { email_address: "reset@example.com" }
      end.to have_enqueued_mail(PasswordsMailer, :reset)
      expect(response).to redirect_to(new_session_path)
    end

    it "responds identically for an unknown address (no user enumeration)" do
      post passwords_path, params: { email_address: "ghost@example.com" }

      expect(response).to redirect_to(new_session_path)
      follow_redirect!
      expect(response.body).to include("Password reset instructions sent (if user with that email address exists).")
    end
  end

  describe "PATCH /passwords/:token" do
    it "resets the password with a valid token and revokes existing sessions" do
      user
      sign_in user
      token = user.password_reset_token

      patch password_path(token), params: { password: "fresh-pw-99", password_confirmation: "fresh-pw-99" }

      expect(response).to redirect_to(new_session_path)
      expect(user.reload.authenticate("fresh-pw-99")).to eq(user)
      expect(user.sessions.count).to eq(0)
    end

    it "rejects an invalid token" do
      patch password_path("bogus"), params: { password: "fresh-pw-99", password_confirmation: "fresh-pw-99" }

      expect(response).to redirect_to(new_password_path)
      follow_redirect!
      expect(response.body).to include("Password reset link is invalid or has expired.")
    end
  end
end
