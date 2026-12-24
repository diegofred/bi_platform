require "rails_helper"

# H-01 — request specs asserting audit rows for representative actions
# (plan §21.1): sources (incl. credential changes), datasets, metrics,
# permission/membership changes, dashboards and exports. The export flows
# are covered in report_exports_spec / export_report_job_spec, which assert
# the AuditEvent rows their former log-line hooks produced.
RSpec.describe "Audit trail", type: :request do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }

  before do
    create(:membership, organization:, user: admin, role: "admin")
    sign_in admin
  end

  describe "data sources" do
    let(:params) do
      { data_source: {
        name: "Sales DB",
        adapter_type: "postgresql",
        configuration: { host: "db.example.com", port: 5432 },
        credentials: { username: "bi_reader", password: "s3cr3t-pw" }
      } }
    end

    it "audits creation with org, user, action, resource and metadata (AC 1)" do
      post data_sources_path, params: params

      event = AuditEvent.order(:id).last
      source = DataSource.order(:id).last
      expect(event).to have_attributes(
        organization: organization, user: admin, action: "data_source.created",
        resource_type: "DataSource", resource_id: source.id
      )
      expect(event.metadata).to include("name" => "Sales DB", "adapter_type" => "postgresql")
    end

    it "audits a credential change as its own event without the secret (AC 2)" do
      source = create(:data_source, organization:)

      patch data_source_path(source),
            params: { data_source: { credentials: { username: "bi_reader", password: "brand-new-pw" } } }

      events = AuditEvent.where(resource_type: "DataSource", resource_id: source.id).order(:id)
      expect(events.map(&:action)).to eq([ "data_source.credentials_changed", "data_source.updated" ])
      expect(events.last.metadata).to include("name" => source.name)
      expect(events.pluck(:metadata).to_json).not_to include("brand-new-pw")
    end

    it "audits an update without credentials as a single updated event" do
      source = create(:data_source, organization:)

      patch data_source_path(source), params: { data_source: { name: "Renamed DB" } }

      expect(AuditEvent.where(resource_type: "DataSource", resource_id: source.id).map(&:action))
        .to eq([ "data_source.updated" ])
    end

    it "audits deletion" do
      source = create(:data_source, organization:)

      delete data_source_path(source)

      expect(AuditEvent.where(resource_type: "DataSource", resource_id: source.id).map(&:action))
        .to eq([ "data_source.deleted" ])
    end

    it "writes no audit row when the action fails" do
      post data_sources_path, params: { data_source: { name: "", adapter_type: "postgresql" } }

      expect(AuditEvent.count).to eq(0)
    end
  end

  describe "datasets" do
    it "audits creation and deletion" do
      dataset = create(:dataset, :with_items_schema, organization:)

      expect do
        post datasets_path, params: { dataset: { name: "Audited DS", definition_json: dataset.definition.to_json } }
      end.to change(AuditEvent, :count).by(1)

      created = Dataset.order(:id).last
      expect(AuditEvent.order(:id).last).to have_attributes(
        action: "dataset.created", resource_type: "Dataset", resource_id: created.id, user: admin
      )

      delete dataset_path(created)
      expect(AuditEvent.where(resource_type: "Dataset", resource_id: created.id).map(&:action))
        .to eq([ "dataset.created", "dataset.deleted" ])
    end
  end

  describe "metrics" do
    it "audits creation with the dataset reference" do
      dataset = create(:dataset, :with_items_schema, organization:)

      post dataset_metrics_path(dataset),
           params: { metric: { name: "Total", field_name: "amount", aggregation: "SUM" } }

      metric = Metric.order(:id).last
      expect(AuditEvent.order(:id).last).to have_attributes(
        action: "metric.created", resource_type: "Metric", resource_id: metric.id, user: admin
      )
      expect(AuditEvent.order(:id).last.metadata).to include("dataset_id" => dataset.id, "aggregation" => "SUM")
    end
  end

  describe "memberships (permission changes)" do
    it "audits a role change with the previous role" do
      member = create(:user)
      membership = create(:membership, organization:, user: member, role: "analyst")

      patch membership_path(membership), params: { membership: { role: "admin" } }

      event = AuditEvent.order(:id).last
      expect(event).to have_attributes(
        action: "membership.role_changed", resource_type: "Membership",
        resource_id: membership.id, user: admin
      )
      expect(event.metadata).to include("role" => "admin", "previous_role" => "analyst")
    end

    it "audits a member removal" do
      member = create(:user)
      membership = create(:membership, organization:, user: member, role: "viewer")

      delete membership_path(membership)

      expect(AuditEvent.order(:id).last).to have_attributes(action: "membership.deleted", resource_type: "Membership",
                                                            resource_id: membership.id)
    end
  end

  describe "dashboards" do
    it "audits creation and deletion" do
      expect do
        post dashboards_path, params: { dashboard: { name: "Audited board" } }
      end.to change(AuditEvent, :count).by(1)

      dashboard = Dashboard.order(:id).last
      expect(AuditEvent.order(:id).last).to have_attributes(
        action: "dashboard.created", resource_type: "Dashboard", resource_id: dashboard.id, user: admin
      )

      delete dashboard_path(dashboard)
      expect(AuditEvent.where(resource_type: "Dashboard", resource_id: dashboard.id).map(&:action))
        .to eq([ "dashboard.created", "dashboard.deleted" ])
    end
  end
end
