# Plan §6.2 role matrix for dashboards, mirroring reports: Analyst+
# compose and manage dashboards (Owner/Admin inherit), while every member
# with an active membership reads them (Viewer read — the §28 flow).
# R-06 — reading is also where the dashboard's visibility applies: a
# "members" dashboard is readable by every active member, a "private" one
# by managers only. Per-widget permission checks happen at render time
# (R-06); the Q-04 executor re-checks dataset authorization on every
# widget query run.
class DashboardPolicy < ApplicationPolicy
  def index? = view_reports?

  # R-06 — the read mode's visibility application (deferred here by R-05's
  # recorded decision, where the allowlist was introduced): a "members"
  # dashboard is readable by every active member (the §28 Viewer flow),
  # while a "private" dashboard is for managers only (Owner/Admin).
  def show? = dashboard_visible?

  def create? = model_data?

  def update? = model_data?

  def destroy? = model_data?

  def duplicate? = model_data?

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none if user.nil? || Current.organization.nil?

      # R-06 — the index mirrors show?: a private dashboard is not listed
      # to members without the manage role, so its existence does not leak.
      # The role matrix stays in one place: the base policy's helper,
      # resolved from the same server-side active membership.
      if ApplicationPolicy.new(user, nil).manage_resources?
        scope.where(organization_id: Current.organization.id)
      else
        scope.where(organization_id: Current.organization.id, visibility: "members")
      end
    end
  end

  private

    def dashboard_visible?
      return false unless view_reports?

      record.visibility != "private" || manage_resources?
    end
end
