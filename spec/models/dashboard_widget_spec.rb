require "rails_helper"

# R-05 — widget-level rules: the same-organization report requirement,
# the numeric bounds, and the placeholder state of a widget whose report
# was deleted or revoked (plan §19.2 case 13).
RSpec.describe DashboardWidget do
  describe "associations and validations" do
    it "belongs to a dashboard and a report of the same organization" do
      widget = create(:dashboard_widget)

      expect(widget).to be_valid
      expect(widget.organization).to eq(widget.dashboard.organization)
      expect(widget.position).to eq(0)
      expect(widget.width).to eq(6)
      expect(widget.height).to eq(4)
      expect(widget.visualization_overrides).to eq({})
    end

    it "rejects a report of another organization (R-05 AC 2)" do
      foreign_report = create(:report) # belongs to another organization

      widget = build(:dashboard_widget, report: foreign_report)

      expect(widget).not_to be_valid
      expect(widget.errors[:report]).to eq([ "belongs to another organization" ])
    end

    it "rejects non-positive sizes and negative positions" do
      expect(build(:dashboard_widget, position: -1)).not_to be_valid
      expect(build(:dashboard_widget, width: 0)).not_to be_valid
      expect(build(:dashboard_widget, height: 0)).not_to be_valid
    end

    it "rejects visualization overrides that are not an object" do
      widget = build(:dashboard_widget, visualization_overrides: "big")

      expect(widget).not_to be_valid
      expect(widget.errors[:visualization_overrides]).to eq([ "must be an object" ])
    end
  end

  describe "placeholder state (R-05 AC 4, plan §19.2 case 13)" do
    it "keeps the widget with a nullified report reference when the report is deleted" do
      widget = create(:dashboard_widget)

      widget.report.destroy!

      expect(widget.reload.report_id).to be_nil
      expect(widget).to be_valid
      expect(widget.report_available?).to be(false)
    end

    it "treats an archived (revoked) report as unavailable" do
      widget = create(:dashboard_widget)
      widget.report.update!(status: "archived")

      expect(widget.reload.report_available?).to be(false)
    end

    it "treats an active report as available" do
      widget = create(:dashboard_widget)

      expect(widget.report_available?).to be(true)
    end
  end
end
