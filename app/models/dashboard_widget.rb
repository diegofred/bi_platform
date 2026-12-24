# R-05 — A dashboard widget (plan §7.4 dashboard_widgets): one report
# placed on a dashboard. The widget identity is a real record (§13.2) —
# the report reference is validated against the dashboard's organization
# in the model and pinned by a composite foreign key at the database
# level, so a widget referencing another org's report cannot exist even
# through a write that bypasses the validations.
#
# The report reference is nullable by design: when a report is deleted the
# foreign key nullifies it and the widget survives to render a defined
# placeholder (R-05 AC 4, plan §19.2 case 13) instead of the dashboard
# losing the widget or erroring.
class DashboardWidget < ApplicationRecord
  belongs_to :dashboard, inverse_of: :dashboard_widgets
  belongs_to :report, optional: true
  # Read-only convenience for specs and views: the widget's organization is
  # the dashboard's (pinned by the composite foreign key, never client
  # input).
  has_one :organization, through: :dashboard

  validates :position, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :width, numericality: { only_integer: true, greater_than: 0 }
  validates :height, numericality: { only_integer: true, greater_than: 0 }
  validate :validate_report_organization
  validate :validate_visualization_overrides

  before_validation do
    self.organization_id = dashboard.organization_id if dashboard
    self.visualization_overrides = {} if visualization_overrides.nil?
    self.visualization_overrides =
      visualization_overrides.stringify_keys if visualization_overrides.is_a?(Hash)
  end

  # R-05 AC 4 (plan §19.2 case 13): a widget whose report was deleted (the
  # reference was nullified) or revoked (archived) renders a defined
  # placeholder instead of an error; the read mode (R-06) reads this.
  def report_available?
    report.present? && report.active?
  end

  private

    def validate_report_organization
      return if report.nil? || dashboard.nil? || report.organization_id == dashboard.organization_id

      errors.add(:report, "belongs to another organization")
    end

    def validate_visualization_overrides
      return if visualization_overrides.is_a?(Hash)

      errors.add(:visualization_overrides, "must be an object")
    end
end
