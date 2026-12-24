require "rails_helper"

# T-04 — Cross-tenant isolation negative test suite (foundation level).
#
# Applies the shared harness (spec/support/tenant_isolation.rb) to the
# tenant-owned resources that exist today and proves the organization-level
# and model/database-level cases of plan §19.2. Later resource specs
# (D-01, S-01, R-01, R-05) reuse the same harness for their resources, e.g.:
#
#   it_behaves_like "a tenant-isolated resource" do
#     let(:resource_sym)    { :data_source }
#     let(:resource_attrs)  { { name: "Sales DB" } }
#     let(:collection_path) { data_sources_path }
#     let(:member_path)     { ->(source) { data_source_path(source) } }
#     let(:create_params)   { { data_source: { name: "Sales DB", ... } } }
#     let(:update_params)   { { data_source: { name: "Renamed" } } }
#     let(:own_marker)      { own_resource.name }
#     let(:foreign_marker)  { foreign_resource.name }
#   end

RSpec.describe "Cross-tenant isolation", type: :request do
  describe "Membership (first tenant-owned resource)" do
    it_behaves_like "a tenant-isolated resource", verbs: %i[update destroy] do
      let(:resource_sym) { :membership }
      # Two organizations each have a member with the same role — the
      # identically named resources of plan §19.2 case 1.
      let(:resource_attrs) { { role: "analyst" } }
      let(:collection_path) { memberships_path }
      let(:member_path) { ->(membership) { membership_path(membership) } }
      let(:create_params) do
        { membership: { email_address: "harness.member@example.com", role: "analyst" } }
      end
      let(:update_params) { { membership: { role: "viewer" } } }
      let(:own_marker) { own_resource.user.email_address }
      let(:foreign_marker) { foreign_resource.user.email_address }
    end
  end

  describe "DataSource (D-01)" do
    it_behaves_like "a tenant-isolated resource" do
      let(:resource_sym) { :data_source }
      # Two organizations each own a source with the same name — the
      # identically named resources of plan §19.2 case 1.
      let(:resource_attrs) { { name: "Sales DB" } }
      let(:collection_path) { data_sources_path }
      let(:member_path) { ->(source) { data_source_path(source) } }
      let(:create_params) do
        { data_source: {
          name: "Sales DB",
          adapter_type: "postgresql",
          configuration: { host: "db.example.com" },
          credentials: { username: "bi_reader", password: "pw" }
        } }
      end
      let(:update_params) { { data_source: { name: "Renamed Source" } } }
      # Both records share the same name, so the index markers are the
      # per-record links the index renders (each contains the record id).
      let(:own_marker) { data_source_path(own_resource) }
      let(:foreign_marker) { data_source_path(foreign_resource) }
    end
  end

  describe "Dataset (S-01)" do
    # Datasets are the analyst's modeling unit, so the least authorized role
    # is analyst, not admin.
    it_behaves_like "a tenant-isolated resource", actor_role: "analyst" do
      let(:resource_sym) { :dataset }
      # Two organizations each own a dataset with the same name — the
      # identically named resources of plan §19.2 case 1.
      let(:resource_attrs) { { name: "Sales" } }
      let(:collection_path) { datasets_path }
      let(:member_path) { ->(dataset) { dataset_path(dataset) } }
      let(:create_params) do
        { dataset: { name: "Sales", definition_json: {}.to_json } }
      end
      let(:update_params) { { dataset: { name: "Renamed Dataset" } } }
      let(:own_marker) { dataset_path(own_resource) }
      let(:foreign_marker) { dataset_path(foreign_resource) }
    end

    it "rejects a definition referencing another organization's data table (AC 3)" do
      organization = create(:organization)
      actor = create(:user)
      create(:membership, organization: organization, user: actor, role: "analyst")
      sign_in actor
      foreign_table = create(:data_table)

      expect do
        post datasets_path, params: { dataset: { name: "Thief",
                                                 definition_json: { source_tables: [ foreign_table.id ] }.to_json } }
      end.not_to change(Dataset, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("references a table outside this organization")
    end
  end

  describe "Report (R-01)" do
    # Reports are the analyst's analysis unit, so the least authorized
    # role is analyst (a Viewer only reads).
    it_behaves_like "a tenant-isolated resource", actor_role: "analyst" do
      let(:resource_sym) { :report }
      # Two organizations each own a report with the same name — the
      # identically named resources of plan §19.2 case 1.
      let(:resource_attrs) { { name: "Quarterly sales" } }
      let(:collection_path) { reports_path }
      let(:member_path) { ->(report) { report_path(report) } }
      let(:create_params) do
        { report: { name: "Quarterly sales", dataset_id: own_resource.dataset_id,
                    query_definition_json: { dataset: own_resource.dataset.slug }.to_json } }
      end
      let(:update_params) { { report: { name: "Renamed Report" } } }
      let(:own_marker) { report_path(own_resource) }
      let(:foreign_marker) { report_path(foreign_resource) }
    end

    it "rejects a report referencing another organization's dataset (AC 4)" do
      organization = create(:organization)
      actor = create(:user)
      create(:membership, organization: organization, user: actor, role: "analyst")
      sign_in actor
      foreign_dataset = create(:dataset, :with_items_schema)

      expect do
        post reports_path, params: { report: { name: "Thief", dataset_id: foreign_dataset.id,
                                               query_definition_json: { dataset: foreign_dataset.slug }.to_json } }
      end.not_to change(Report, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("belongs to another organization")
    end
  end

  describe "Dashboard (R-05)" do
    # Dashboards are the analyst's composition surface, so the least
    # authorized role is analyst (a Viewer only reads).
    it_behaves_like "a tenant-isolated resource", actor_role: "analyst" do
      let(:resource_sym) { :dashboard }
      # Two organizations each own a dashboard with the same name — the
      # identically named resources of plan §19.2 case 1.
      let(:resource_attrs) { { name: "Ops overview" } }
      let(:collection_path) { dashboards_path }
      let(:member_path) { ->(dashboard) { dashboard_path(dashboard) } }
      let(:create_params) { { dashboard: { name: "Ops overview" } } }
      let(:update_params) { { dashboard: { name: "Renamed Dashboard" } } }
      let(:own_marker) { dashboard_path(own_resource) }
      let(:foreign_marker) { dashboard_path(foreign_resource) }
    end

    it "rejects a widget referencing another organization's report (R-05 AC 2)" do
      organization = create(:organization)
      actor = create(:user)
      create(:membership, organization: organization, user: actor, role: "analyst")
      sign_in actor
      foreign_report = create(:report)

      expect do
        post dashboards_path, params: { dashboard: { name: "Thief",
                                                     dashboard_widgets_attributes: {
                                                       "0" => { report_id: foreign_report.id,
                                                                position: 0, width: 6, height: 4 }
                                                     } } }
      end.not_to change(DashboardWidget, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("belongs to another organization")
    end
  end

  describe "same-named organizations (plan §19.2 case 1)" do
    it "keeps two identically named organizations independent" do
      owner_a = create(:user)
      owner_b = create(:user)

      org_a = Organization.new(name: "Acme Analytics")
      expect(org_a.save_with_owner(owner_a)).to be(true)
      org_b = Organization.new(name: "Acme Analytics")
      expect(org_b.save_with_owner(owner_b)).to be(true)

      expect(org_a.slug).to eq("acme-analytics")
      expect(org_b.slug).to eq("acme-analytics-2")

      sign_in owner_a
      foreign_membership = org_b.memberships.find_by(user: owner_b)

      patch membership_path(foreign_membership), params: { membership: { role: "viewer" } }

      expect(response).to have_http_status(:not_found)
      expect(foreign_membership.reload.role).to eq("owner")
    end
  end

  describe "a member of both organizations" do
    let(:org_a) { create(:organization) }
    let(:org_b) { create(:organization) }

    it "cannot manage their own membership of the other organization" do
      user = create(:user)
      # The earlier created_at makes org A the resolved tenant context.
      create(:membership, organization: org_a, user: user, role: "admin", created_at: 2.minutes.ago)
      foreign = create(:membership, organization: org_b, user: user, role: "admin")
      sign_in user

      patch membership_path(foreign), params: { membership: { role: "viewer" } }

      expect(response).to have_http_status(:not_found)
      expect(foreign.reload.role).to eq("admin")

      expect do
        delete membership_path(foreign)
      end.not_to change(Membership, :count)

      expect(response).to have_http_status(:not_found)
      expect(foreign.reload.role).to eq("admin")
    end
  end

  describe "model and database level (acceptance criterion 2)" do
    it "rejects a duplicate membership at model level" do
      membership = create(:membership)
      duplicate = Membership.new(organization: membership.organization, user: membership.user, role: "viewer")

      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:user_id]).to be_present
    end

    it "rejects a duplicate membership at the database level" do
      membership = create(:membership)

      expect { membership.dup.save(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    # A user may legitimately belong to several organizations, so a
    # model-level cross-parent rejection does not apply to Membership: the
    # cross-organization create is rejected server-side instead (the
    # harness's forged-parent example). Later resources with a tenant-owned
    # parent record must add their own model-level cross-parent check here.
  end

  describe "model-level cross-parent checks for nested resources" do
    # S-02 — dimensions and metrics are owned through their dataset; the
    # organization is always derived server-side from the dataset (plan
    # §6.3), so a record can never end up attached to another organization's
    # dataset, whatever the caller passes.
    it "derives a dimension's organization from its dataset" do
      dataset = create(:dataset, :with_items_schema)
      dimension = Dimension.new(dataset: dataset, organization: create(:organization))

      dimension.valid?

      expect(dimension.organization_id).to eq(dataset.organization_id)
    end

    it "derives a metric's organization from its dataset" do
      dataset = create(:dataset, :with_items_schema)
      metric = Metric.new(dataset: dataset, organization: create(:organization))

      metric.valid?

      expect(metric.organization_id).to eq(dataset.organization_id)
    end
  end
end
