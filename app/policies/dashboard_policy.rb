# Plan §6.2 role matrix for dashboards, mirroring reports: Analyst+
# compose and manage dashboards (Owner/Admin inherit), while every member
# with an active membership reads them (Viewer read — the §28 flow).
# Per-widget permission checks happen at render time (R-06); the Q-04
# executor re-checks dataset authorization on every widget query run.
class DashboardPolicy < ApplicationPolicy
  def index? = view_reports?

  def show? = view_reports?

  def create? = model_data?

  def update? = model_data?

  def destroy? = model_data?

  def duplicate? = model_data?

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none if user.nil? || Current.organization.nil?

      scope.where(organization_id: Current.organization.id)
    end
  end
end
