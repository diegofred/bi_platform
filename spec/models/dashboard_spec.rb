require "rails_helper"

# R-05 — model specs for the dashboard data model: the §13.2 layout
# contract (schema shape, bounds, positive sizes, no overlaps, real widget
# identities), the widget's same-organization report rule, and the
# duplicate behavior.
RSpec.describe Dashboard do
  # A dashboard with one placed widget: layout assertions run against the
  # widget's own dashboard, so the identity check passes and the specific
  # rule under test is what fails.
  def dashboard_with_widget
    dashboard = create(:dashboard)
    widget = create(:dashboard_widget, dashboard: dashboard)
    [ dashboard, widget ]
  end

  def widget_layout(widget, x:, y: 0, width: 6, height: 4)
    { "id" => widget.id, "x" => x, "y" => y, "width" => width, "height" => height }
  end

  describe "validations" do
    it "requires a name and a known visibility" do
      dashboard = create(:dashboard)

      expect(dashboard).to be_valid
      expect(dashboard.visibility).to eq("members")

      expect(build(:dashboard, name: "")).not_to be_valid
      expect(build(:dashboard, visibility: "everyone")).not_to be_valid
    end

    it "accepts an empty layout and defaults the JSONB columns" do
      dashboard = create(:dashboard)

      expect(dashboard.layout).to eq({})
      expect(dashboard.filters_configuration).to eq({})
    end

    it "rejects a layout that is not an object" do
      dashboard = build(:dashboard, layout: "twelve columns")

      expect(dashboard).not_to be_valid
      expect(dashboard.errors[:layout]).to eq([ "must be an object" ])
    end

    it "rejects a columns value outside the bounded grid" do
      expect(build(:dashboard, layout: { "columns" => 0, "widgets" => [] })).not_to be_valid
      expect(build(:dashboard, layout: { "columns" => 25, "widgets" => [] })).not_to be_valid
      expect(build(:dashboard, layout: { "columns" => "twelve", "widgets" => [] })).not_to be_valid

      dashboard, widget = dashboard_with_widget
      dashboard.layout = { "columns" => 12, "widgets" => [ widget_layout(widget, x: 0, width: 12) ] }
      expect(dashboard).to be_valid
    end

    it "rejects widget entries that are not the §13.2 shape" do
      expect(build(:dashboard, layout: { "columns" => 12, "widgets" => "two" })).not_to be_valid
      expect(build(:dashboard, layout: { "columns" => 12, "widgets" => [ "widget-1" ] })).not_to be_valid
      expect(build(:dashboard, layout: { "columns" => 12, "widgets" => [ { "id" => "widget-1" } ] }))
        .not_to be_valid
      expect(build(:dashboard, layout: { "columns" => 12, "widgets" => [ { "id" => 1, "x" => 0 } ] }))
        .not_to be_valid
    end

    it "rejects widget ids that are not real widgets of this dashboard (§13.2 identity rule)" do
      foreign_widget = create(:dashboard_widget)
      layout = { "columns" => 12, "widgets" => [ widget_layout(foreign_widget, x: 0) ] }
      dashboard = build(:dashboard, layout: layout)

      expect(dashboard).not_to be_valid
      expect(dashboard.errors[:layout])
        .to include("widget #{foreign_widget.id} is not a widget of this dashboard")
    end

    it "rejects coordinates outside the grid and non-positive sizes" do
      dashboard, widget = dashboard_with_widget

      dashboard.layout = { "columns" => 12, "widgets" => [ widget_layout(widget, x: -1, y: 0) ] }
      expect(dashboard.tap(&:valid?).errors[:layout]).to include(match(/x >= 0 and y >= 0/))

      dashboard.layout = { "columns" => 12, "widgets" => [ widget_layout(widget, x: 0, width: 0) ] }
      expect(dashboard.tap(&:valid?).errors[:layout]).to include(match(/positive width and height/))

      dashboard.layout = { "columns" => 12, "widgets" => [ widget_layout(widget, x: 7) ] }
      expect(dashboard.tap(&:valid?).errors[:layout]).to include(match(/exceeds the 12-column grid/))
    end

    it "rejects overlapping widgets and accepts edge-touching ones (R-05 AC 1)" do
      dashboard, first = dashboard_with_widget
      second = create(:dashboard_widget, dashboard: dashboard)

      dashboard.layout = { "columns" => 12, "widgets" => [
        widget_layout(first, x: 0, y: 0), widget_layout(second, x: 3, y: 1)
      ] }
      expect(dashboard).not_to be_valid
      expect(dashboard.errors[:layout]).to include("widgets #{first.id} and #{second.id} overlap")

      dashboard.layout = { "columns" => 12, "widgets" => [
        widget_layout(first, x: 0, y: 0), widget_layout(second, x: 6, y: 0)
      ] }
      expect(dashboard).to be_valid
    end
  end

  describe "#duplicate" do
    it "copies the dashboard with its widgets and remaps the layout ids (R-05 AC 3)" do
      dashboard = create(:dashboard, :with_widgets, name: "Ops overview")
      original_layout = dashboard.layout
      original_widget_ids = dashboard.dashboard_widgets.order(:position).ids

      copy = dashboard.duplicate(created_by: dashboard.created_by)

      expect(copy).to be_persisted
      expect(copy.name).to eq("Ops overview (copy)")
      expect(copy.organization).to eq(dashboard.organization)
      expect(copy.visibility).to eq(dashboard.visibility)
      expect(copy.id).not_to eq(dashboard.id)

      expect(copy.dashboard_widgets.count).to eq(dashboard.dashboard_widgets.count)
      expect(copy.dashboard_widgets.order(:position).map(&:report_id))
        .to eq(dashboard.dashboard_widgets.order(:position).map(&:report_id))
      expect(copy.dashboard_widgets.ids & original_widget_ids).to be_empty

      copy_ids = copy.layout["widgets"].map { |entry| entry["id"] }
      expect(copy_ids).to match_array(copy.dashboard_widgets.ids)
      expect(copy.layout["columns"]).to eq(original_layout["columns"])

      # The original is untouched.
      expect(dashboard.reload.layout).to eq(original_layout)
      expect(dashboard.name).to eq("Ops overview")
    end

    # R-07 regression: the copied filters' widget mappings are keyed by the
    # original widget ids, which do not exist on the copy when its save
    # validates the declarations — the duplicate must remap them to the
    # copies' real widget ids.
    it "remaps the filters' widget mappings to the copies' widget ids" do
      dashboard = create(:dashboard)
      dataset = create(:dataset, :with_items_schema, organization: dashboard.organization)
      dimension = create(:dimension, dataset: dataset, name: "name", data_type: "string")
      report = create(:report, organization: dashboard.organization, dataset: dataset)
      widget = create(:dashboard_widget, dashboard: dashboard, report: report)
      dashboard.update!(filters_configuration: { "filters" => [
        { "id" => "filter_1", "label" => "Name", "data_type" => "string",
          "operator" => "equals", "mappings" => { widget.id.to_s => dimension.name } }
      ] })

      copy = dashboard.duplicate

      copy_widget = copy.dashboard_widgets.first
      expect(copy.filter_definitions.first[:mappings])
        .to eq({ copy_widget.id => dimension.name })
      expect(dashboard.reload.filter_definitions.first[:mappings])
        .to eq({ widget.id => dimension.name })
    end
  end
end
