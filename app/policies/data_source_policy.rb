# Plan §6.2: Admin manages sources (Owner inherits); Analyst models data but
# does not manage sources; Viewer only reads shared dashboards/reports. The
# role is resolved server-side by ApplicationPolicy from the user's active
# membership in Current.organization.
class DataSourcePolicy < ApplicationPolicy
  def index? = manage_resources?

  def show? = manage_resources?

  def create? = manage_resources?

  def update? = manage_resources?

  def destroy? = manage_resources?

  # D-05 — async connector operations are source management actions.
  def test_connection? = manage_resources?

  def discover_schema? = manage_resources?

  # I-06 — uploading a CSV file replaces the source's file, which is an
  # update of the source (same role matrix as update?).
  def upload? = manage_resources?

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none if user.nil? || Current.organization.nil?

      scope.where(organization_id: Current.organization.id)
    end
  end
end
