require 'rails_helper'

RSpec.describe "Authentication protection", type: :request do
  it "redirects unauthenticated visitors from the protected placeholder page to sign-in" do
    get root_path

    expect(response).to redirect_to(new_session_path)
  end

  it "renders the placeholder page for authenticated users" do
    user = create(:user, email_address: "member@example.com")
    sign_in user

    get root_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Signed in as")
    expect(response.body).to include("member@example.com")
  end
end
