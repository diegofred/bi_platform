require "rails_helper"

# Widget removal keeps the dashboard saveable (dashboard-composition): a
# save that destroys a widget drops the destroyed widget's global-filter
# mappings in the same request, so removing a mapped widget succeeds and the
# filter keeps the surviving widgets' mappings. A mapping referencing a
# widget destroyed in a PREVIOUS request is still rejected by the model's
# validation (the declaration must never reference a missing widget).
RSpec.describe "Dashboard widget removal", type: :request do
  let(:organization) { create(:organization) }
  let(:owner) { create(:user) }
  let(:dashboard) { create(:dashboard, organization: organization) }

  def sales_dataset
    @sales_dataset ||= begin
      dataset = create(:dataset, :with_items_schema, organization: organization, name: "Sales")
      dataset.update!(status: "active")
      dataset
    end
  end

  def report_a
    @report_a ||= create(:report, :with_items_definition, organization: organization,
                                                          dataset: sales_dataset, name: "Report A")
  end

  def report_b
    @report_b ||= create(:report, :with_items_definition, organization: organization,
                                                          dataset: sales_dataset, name: "Report B")
  end

  def widget_a
    @widget_a ||= create(:dashboard_widget, dashboard: dashboard, report: report_a, position: 0)
  end

  def widget_b
    @widget_b ||= create(:dashboard_widget, dashboard: dashboard, report: report_b, position: 1)
  end

  before do
    create(:membership, organization: organization, user: owner, role: "owner")
    sign_in owner
    widget_a
    widget_b
  end

  it "saves when removing a widget mapped by a global filter and keeps the other mapping" do
    patch dashboard_path(dashboard), params: {
      dashboard: {
        name: dashboard.name,
        dashboard_widgets_attributes: {
          "0" => { id: widget_a.id, report_id: report_a.id, position: 0, width: 6, height: 4, _destroy: "1" },
          "1" => { id: widget_b.id, report_id: report_b.id, position: 1, width: 6, height: 4, _destroy: "0" }
        },
        filters: {
          "region" => { label: "Region", operator: "equals", data_type: "string",
                        mappings: { widget_a.id.to_s => "name", widget_b.id.to_s => "name" } }
        }
      }
    }

    expect(response).to redirect_to(dashboard_path(dashboard))
    expect(DashboardWidget.exists?(widget_a.id)).to be(false)
    expect(dashboard.reload.filter_definitions).to contain_exactly(
      hash_including(id: "region", mappings: { widget_b.id => "name" })
    )
  end

  it "saves when removing the only mapped widget and leaves the filter with no mappings" do
    patch dashboard_path(dashboard), params: {
      dashboard: {
        name: dashboard.name,
        dashboard_widgets_attributes: {
          "0" => { id: widget_a.id, report_id: report_a.id, position: 0, width: 6, height: 4, _destroy: "1" },
          "1" => { id: widget_b.id, report_id: report_b.id, position: 1, width: 6, height: 4, _destroy: "0" }
        },
        filters: {
          "region" => { label: "Region", operator: "equals", data_type: "string",
                        mappings: { widget_a.id.to_s => "name" } }
        }
      }
    }

    expect(response).to redirect_to(dashboard_path(dashboard))
    expect(DashboardWidget.exists?(widget_a.id)).to be(false)
    expect(dashboard.reload.filter_definitions).to contain_exactly(
      hash_including(id: "region", mappings: {})
    )
  end

  it "still rejects a mapping referencing a widget destroyed in a previous request" do
    widget_a.destroy

    patch dashboard_path(dashboard), params: {
      dashboard: {
        name: dashboard.name,
        filters: {
          "region" => { label: "Region", operator: "equals", data_type: "string",
                        mappings: { widget_a.id.to_s => "name" } }
        }
      }
    }

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.body).to include("maps an unknown widget")
  end

  it "removes an unmapped widget as before" do
    patch dashboard_path(dashboard), params: {
      dashboard: {
        name: dashboard.name,
        dashboard_widgets_attributes: {
          "0" => { id: widget_a.id, report_id: report_a.id, position: 0, width: 6, height: 4, _destroy: "1" },
          "1" => { id: widget_b.id, report_id: report_b.id, position: 1, width: 6, height: 4, _destroy: "0" }
        }
      }
    }

    expect(response).to redirect_to(dashboard_path(dashboard))
    expect(DashboardWidget.exists?(widget_a.id)).to be(false)
    expect(DashboardWidget.exists?(widget_b.id)).to be(true)
  end
end
