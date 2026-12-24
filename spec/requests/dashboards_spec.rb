require "rails_helper"

# R-05 — request specs for the dashboard CRUD and duplicate endpoint
# (plan §15): role-gated CRUD with tenant isolation, the §13.2 layout
# validated server-side with stable errors, widgets referencing reports of
# the same organization only, and the defined placeholder for a widget
# whose report was deleted or revoked.
RSpec.describe "Dashboards", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:report) { create(:report, organization: organization) }

  before do
    create(:membership, organization: organization, user: analyst, role: "analyst")
    sign_in analyst
  end

  describe "GET /dashboards" do
    it "lists the organization's dashboards" do
      create(:dashboard, organization: organization, name: "Ops overview")

      get dashboards_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Ops overview")
    end

    it "renders the empty state" do
      get dashboards_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("No dashboards yet.")
    end

    it "returns JSON per §15" do
      create(:dashboard, organization: organization, name: "Ops overview")

      get dashboards_path(format: :json)

      expect(response.parsed_body).to contain_exactly(a_hash_including("name" => "Ops overview"))
    end
  end

  describe "POST /dashboards" do
    let(:valid_params) do
      { dashboard: { name: "Ops overview", visibility: "members",
                     dashboard_widgets_attributes: { "0" => { report_id: report.id, position: 0,
                                                              width: 6, height: 4 } } } }
    end

    it "creates the dashboard with its widget, attributed to the creator" do
      expect { post dashboards_path, params: valid_params }.to change(Dashboard, :count).by(1)

      dashboard = Dashboard.order(:id).last
      expect(dashboard.created_by).to eq(analyst)
      expect(dashboard.updated_by).to eq(analyst)
      expect(dashboard.organization).to eq(organization)
      expect(dashboard.visibility).to eq("members")
      expect(dashboard.dashboard_widgets.count).to eq(1)
      expect(dashboard.dashboard_widgets.first.report).to eq(report)
      expect(response).to redirect_to(dashboard_path(dashboard))
    end

    it "rejects a widget referencing another organization's report (R-05 AC 2)" do
      foreign_report = create(:report)

      expect do
        post dashboards_path, params: { dashboard: { name: "Thief",
                                                     dashboard_widgets_attributes: {
                                                       "0" => { report_id: foreign_report.id,
                                                                position: 0, width: 6, height: 4 }
                                                     } } }
      end.not_to change(Dashboard, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("belongs to another organization")
    end

    it "rejects a layout whose widget id is not a real widget of the dashboard (R-05 AC 1)" do
      # A dashboard being created has no widgets yet, so any placed id is
      # not a widget of it — the §13.2 identity rule rejects the layout.
      widget = create(:dashboard_widget, dashboard: create(:dashboard, organization: organization))
      layout = { columns: 12, widgets: [ { id: widget.id, x: 0, y: 0, width: 6, height: 4 } ] }

      post dashboards_path, params: { dashboard: { name: "Broken", layout_json: layout.to_json } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("widget #{widget.id} is not a widget of this dashboard")
    end

    it "rejects malformed layout JSON" do
      post dashboards_path, params: { dashboard: { name: "Broken", layout_json: "{oops" } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Layout must be valid JSON.")
    end

    it "denies a viewer (R-05 AC 3)" do
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      expect { post dashboards_path, params: valid_params }.not_to change(Dashboard, :count)
      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "ignores a forged organization_id (tenant comes from Current)" do
      other_org = create(:organization)

      expect { post dashboards_path, params: valid_params.merge(organization_id: other_org.id) }
        .to change { Dashboard.where(organization_id: organization.id).count }.by(1)
    end
  end

  describe "GET /dashboards/:id" do
    it "shows the dashboard with its widgets" do
      dashboard = create(:dashboard, :with_widgets, organization: organization)

      get dashboard_path(dashboard)

      expect(response).to have_http_status(:ok)
      dashboard.dashboard_widgets.each do |widget|
        expect(response.body).to include(widget.report.name)
      end
    end

    it "renders the defined placeholder for a widget whose report was deleted (R-05 AC 4)" do
      dashboard = create(:dashboard, :with_widgets, organization: organization)
      widget = dashboard.dashboard_widgets.first
      widget.report.destroy!

      get dashboard_path(dashboard)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Report no longer available")
    end

    it "renders the defined placeholder for a widget whose report was revoked (archived)" do
      dashboard = create(:dashboard, :with_widgets, organization: organization)
      widget = dashboard.dashboard_widgets.first
      widget.report.update!(status: "archived")

      get dashboard_path(dashboard)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Report no longer available")
    end

    it "returns JSON per §15 including the layout and widget state" do
      dashboard = create(:dashboard, :with_widgets, organization: organization)
      widget = dashboard.dashboard_widgets.first
      widget.report.destroy!

      get dashboard_path(dashboard, format: :json)

      body = response.parsed_body
      expect(body["layout"]["columns"]).to eq(Dashboard::DEFAULT_COLUMNS)
      expect(body["widgets"].first).to include(
        "report_id" => nil, "report_available" => false
      )
    end

    it "404s a dashboard of another organization (tenant isolation)" do
      foreign_dashboard = create(:dashboard)

      get dashboard_path(foreign_dashboard)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "PATCH /dashboards/:id" do
    let(:dashboard) { create(:dashboard, :with_widgets, organization: organization) }

    it "updates name, visibility and layout" do
      widget = dashboard.dashboard_widgets.first
      layout = { columns: 12, widgets: [ { id: widget.id, x: 0, y: 0, width: 12, height: 4 } ] }

      patch dashboard_path(dashboard), params: { dashboard: {
        name: "Renamed", visibility: "private", layout_json: layout.to_json
      } }

      expect(response).to redirect_to(dashboard_path(dashboard))
      expect(dashboard.reload.name).to eq("Renamed")
      expect(dashboard.visibility).to eq("private")
      expect(dashboard.layout["widgets"].first).to include("width" => 12)
    end

    it "rejects an invalid layout with a stable error and keeps the stored one" do
      original = dashboard.layout
      widget = dashboard.dashboard_widgets.first
      layout = { columns: 12, widgets: [ { id: widget.id, x: 0, y: 0, width: 0, height: 4 } ] }

      patch dashboard_path(dashboard), params: { dashboard: { layout_json: layout.to_json } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("must have positive width and height")
      expect(dashboard.reload.layout).to eq(original)
    end

    it "denies a viewer" do
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      patch dashboard_path(dashboard), params: { dashboard: { name: "Hijacked" } }

      expect(dashboard.reload.name).not_to eq("Hijacked")
      expect(response).to redirect_to(root_path)
    end
  end

  describe "DELETE /dashboards/:id" do
    it "deletes the dashboard with its widgets" do
      dashboard = create(:dashboard, :with_widgets, organization: organization)

      expect { delete dashboard_path(dashboard) }.to change(Dashboard, :count).by(-1)
        .and change(DashboardWidget, :count).by(-2)
      expect(response).to redirect_to(dashboards_path)
    end

    it "denies a viewer" do
      dashboard = create(:dashboard, organization: organization)
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      expect { delete dashboard_path(dashboard) }.not_to change(Dashboard, :count)
      expect(response).to redirect_to(root_path)
    end
  end

  describe "POST /dashboards/:id/duplicate" do
    it "duplicates the dashboard with its widgets and remapped layout (R-05 AC 3)" do
      dashboard = create(:dashboard, :with_widgets, organization: organization)

      expect { post duplicate_dashboard_path(dashboard) }.to change(Dashboard, :count).by(1)
        .and change(DashboardWidget, :count).by(2)

      copy = Dashboard.order(:id).last
      expect(copy.name).to eq("#{dashboard.name} (copy)")
      expect(copy.created_by).to eq(analyst)
      expect(copy.dashboard_widgets.ids & dashboard.dashboard_widgets.ids).to be_empty
      expect(copy.layout["widgets"].map { |entry| entry["id"] })
        .to match_array(copy.dashboard_widgets.ids)
      expect(response).to redirect_to(dashboard_path(copy))
    end

    it "denies a viewer" do
      dashboard = create(:dashboard, organization: organization)
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      expect { post duplicate_dashboard_path(dashboard) }.not_to change(Dashboard, :count)
      expect(response).to redirect_to(root_path)
    end
  end

  # -- R-06: the builder ----------------------------------------------------

  describe "R-06 builder round trips (PATCH with builder_op)" do
    let(:dashboard) { create(:dashboard, organization: organization) }

    it "adds a widget from the builder's add control and re-derives the layout" do
      expect do
        patch dashboard_path(dashboard), params: {
          builder_op: "add_widget", add_widget_report_id: report.id,
          dashboard: { name: dashboard.name }
        }
      end.to change { dashboard.dashboard_widgets.count }.by(1)

      expect(response).to redirect_to(edit_dashboard_path(dashboard))
      widget = dashboard.dashboard_widgets.last
      expect(widget.report).to eq(report)
      expect(widget.position).to eq(0)
      expect(dashboard.reload.layout["widgets"].map { |entry| entry["id"] }).to eq([ widget.id ])
    end

    it "moves a widget up and re-derives the layout in the new order" do
      first_widget = create(:dashboard_widget, dashboard: dashboard, report: report, position: 0)
      second_widget = create(:dashboard_widget, dashboard: dashboard,
                                                report: create(:report, organization: organization),
                                                position: 1)

      patch dashboard_path(dashboard), params: {
        builder_op: "move_up:#{second_widget.id}", dashboard: { name: dashboard.name }
      }

      expect(response).to redirect_to(edit_dashboard_path(dashboard))
      expect(second_widget.reload.position).to eq(0)
      expect(first_widget.reload.position).to eq(1)
      expect(dashboard.reload.layout["widgets"].map { |entry| entry["id"] })
        .to eq([ second_widget.id, first_widget.id ])
    end

    it "rejects an add without a chosen report" do
      expect do
        patch dashboard_path(dashboard), params: {
          builder_op: "add_widget", add_widget_report_id: "",
          dashboard: { name: dashboard.name }
        }
      end.not_to change(DashboardWidget, :count)

      expect(response).to redirect_to(edit_dashboard_path(dashboard))
      expect(flash[:alert]).to eq("Choose a report to add as a widget.")
    end

    it "denies a viewer" do
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      patch dashboard_path(dashboard), params: {
        builder_op: "add_widget", add_widget_report_id: report.id,
        dashboard: { name: dashboard.name }
      }

      expect(dashboard.reload.dashboard_widgets).to be_empty
      expect(response).to redirect_to(root_path)
    end
  end

  describe "R-06 layout derivation (the builder form posts no layout JSON)" do
    it "derives the §13.2 layout from the widget rows on save" do
      dashboard = create(:dashboard, organization: organization)
      widget = create(:dashboard_widget, dashboard: dashboard, report: report,
                                         position: 0, width: 5, height: 3)

      patch dashboard_path(dashboard), params: { dashboard: {
        name: dashboard.name,
        dashboard_widgets_attributes: { "0" => { id: widget.id, report_id: report.id,
                                                 position: 0, width: 5, height: 3 } }
      } }

      expect(response).to redirect_to(dashboard_path(dashboard))
      expect(dashboard.reload.layout).to eq(
        "columns" => 12,
        "widgets" => [ { "id" => widget.id, "x" => 0, "y" => 0, "width" => 5, "height" => 3 } ]
      )
    end

    it "rejects a derived layout whose widget exceeds the grid and rolls the save back" do
      dashboard = create(:dashboard, organization: organization)
      widget = create(:dashboard_widget, dashboard: dashboard, report: report,
                                         position: 0, width: 6, height: 4)
      original_layout = dashboard.layout

      patch dashboard_path(dashboard), params: { dashboard: {
        name: dashboard.name,
        dashboard_widgets_attributes: { "0" => { id: widget.id, report_id: report.id,
                                                 position: 0, width: 13, height: 4 } }
      } }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("exceeds the 12-column grid")
      expect(widget.reload.width).to eq(6)
      expect(dashboard.reload.layout).to eq(original_layout)
    end
  end

  # -- R-06: the read mode's visibility application -------------------------

  describe "R-06 read mode visibility" do
    it "denies a viewer a private dashboard" do
      dashboard = create(:dashboard, organization: organization, visibility: "private")
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      get dashboard_path(dashboard)

      expect(response).to redirect_to(root_path)
      expect(flash[:alert]).to eq("You are not allowed to perform this action.")
    end

    it "hides private dashboards from the index of a member without the manage role" do
      create(:dashboard, organization: organization, name: "Shared board", visibility: "members")
      create(:dashboard, organization: organization, name: "Secret board", visibility: "private")
      viewer = create(:user)
      create(:membership, organization: organization, user: viewer, role: "viewer")
      sign_in viewer

      get dashboards_path

      expect(response.body).to include("Shared board")
      expect(response.body).not_to include("Secret board")
    end

    it "lists private dashboards to an owner" do
      create(:dashboard, organization: organization, name: "Shared board", visibility: "members")
      create(:dashboard, organization: organization, name: "Secret board", visibility: "private")
      owner = create(:user)
      create(:membership, organization: organization, user: owner, role: "owner")
      sign_in owner

      get dashboards_path

      expect(response.body).to include("Shared board")
      expect(response.body).to include("Secret board")
    end
  end
end
