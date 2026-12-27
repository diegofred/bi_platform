require "rails_helper"

# Member management Turbo Stream responses (application-ui-experience): a
# form marked data-turbo-stream receives stream responses that update the
# member list in place (append/replace/remove the row) and confirm with a
# toast, without a full page reload. Plain HTML submissions keep the
# redirect + flash path (progressive enhancement).
RSpec.describe "Membership streams", type: :request do
  let(:organization) { create(:organization) }
  let(:owner) { create(:user) }
  let(:stream_headers) { { "Accept" => "text/vnd.turbo-stream.html" } }

  before do
    create(:membership, organization:, user: owner, role: "owner")
    sign_in owner
  end

  it "appends the new member row and a toast on create" do
    post memberships_path, params: { membership: { email_address: "new.member@example.com",
                                                   role: "viewer" } }, headers: stream_headers

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/vnd.turbo-stream.html")
    expect(response.body).to include('action="append" target="members-table-body"')
    expect(response.body).to include("new.member@example.com")
    expect(response.body).to include('action="append" target="toasts"')
    expect(response.body).to include("added")
  end

  it "replaces the row on role change" do
    membership = create(:membership, organization:, role: "viewer")

    patch membership_path(membership),
          params: { membership: { role: "analyst" } }, headers: stream_headers

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('action="replace" target="membership_%d"' % membership.id)
    expect(response.body).to include("analyst")
  end

  it "removes the row and appends a toast on destroy" do
    membership = create(:membership, organization:, role: "viewer")

    delete membership_path(membership), headers: stream_headers

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('action="remove" target="membership_%d"' % membership.id)
    expect(response.body).to include('action="append" target="toasts"')
  end
end
