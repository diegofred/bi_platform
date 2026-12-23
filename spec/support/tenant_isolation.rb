# T-04 — Cross-tenant isolation harness (plan §19.2 cases 1–2).
#
# Shared example proving that two organizations owning identically configured
# resources cannot read, update, delete or reference each other's records.
# Later resource specs (D-01, S-01, R-01, R-05) include it with their own
# lets; these assertions must never be weakened to make a resource pass —
# if a resource cannot satisfy them, the defect is in the resource.
#
# Required lets (defined by the including spec):
#   resource_sym      FactoryBot factory name of the tenant-owned resource.
#   resource_attrs    attributes shared by both organizations' resources —
#                     the "same-named resources" scenario (e.g. same name).
#   collection_path   GET index path of the resource.
#   member_path       lambda(resource) → show/update/destroy path.
#   create_params     params for POST create (valid for the actor role).
#   update_params     params for PATCH update.
#   own_marker        string that must appear in the index response (the
#                     current organization's record).
#   foreign_marker    string that must not appear in the index response
#                     (the other organization's record).
#
# Optional keyword arguments:
#   verbs             record verbs the resource exposes (default
#                     %i[show update destroy]); omit verbs that have no
#                     routes, e.g. a resource without a show action.
#   actor_role        role of the signed-in member of the current
#                     organization (default "admin", the least role that
#                     manages resources).
RSpec.shared_examples "a tenant-isolated resource" do |verbs: %i[show update destroy], actor_role: "admin"|
  let(:org_a) { create(:organization) }
  let(:org_b) { create(:organization) }
  let(:actor) { create(:user) }

  let(:own_resource) { create(resource_sym, resource_attrs.merge(organization: org_a)) }
  let(:foreign_resource) { create(resource_sym, resource_attrs.merge(organization: org_b)) }

  before do
    # The actor's active membership makes them the current organization's
    # resource manager; both resources must exist before the requests.
    create(:membership, organization: org_a, user: actor, role: actor_role)
    own_resource
    foreign_resource
    sign_in actor
  end

  it "includes the current organization's record in the index" do
    get collection_path

    expect(response.body).to include(own_marker)
  end

  it "excludes the foreign organization's record from the index" do
    get collection_path

    expect(response.body).not_to include(foreign_marker)
  end

  it "denies reading a foreign resource", if: verbs.include?(:show) do
    get instance_exec(foreign_resource, &member_path)

    expect(response.status).to be_in([ 403, 404 ])
  end

  it "denies updating a foreign resource", if: verbs.include?(:update) do
    patch instance_exec(foreign_resource, &member_path), params: update_params

    expect(response.status).to be_in([ 403, 404 ])
  end

  it "leaves a foreign resource unchanged after a denied update", if: verbs.include?(:update) do
    original = foreign_resource.attributes

    patch instance_exec(foreign_resource, &member_path), params: update_params

    expect(foreign_resource.reload.attributes).to eq(original)
  end

  it "denies deleting a foreign resource", if: verbs.include?(:destroy) do
    delete instance_exec(foreign_resource, &member_path)

    expect(response.status).to be_in([ 403, 404 ])
  end

  it "keeps a foreign resource after a denied delete", if: verbs.include?(:destroy) do
    expect do
      delete instance_exec(foreign_resource, &member_path)
    end.not_to change(foreign_resource.class, :count)
  end

  it "creates the record in the current organization despite a forged parent" do
    expect do
      post collection_path, params: create_params.merge(organization_id: org_b.id)
    end.to change { foreign_resource.class.where(organization_id: org_a.id).count }.by(1)
  end

  it "never creates a record in the foreign organization" do
    expect do
      post collection_path, params: create_params.merge(organization_id: org_b.id)
    end.not_to change { foreign_resource.class.where(organization_id: org_b.id).count }
  end
end
