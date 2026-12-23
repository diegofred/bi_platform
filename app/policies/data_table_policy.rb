# D-06 — Browsing and selecting discovered tables is data modeling work
# (plan §6.2: Analyst models data; Owner/Admin inherit). A Viewer only reads
# shared dashboards/reports and gets no schema access.
class DataTablePolicy < ApplicationPolicy
  def index? = model_data?

  def show? = model_data?

  def update? = model_data?

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none if user.nil? || Current.organization.nil?

      scope.where(organization_id: Current.organization.id)
    end
  end
end
