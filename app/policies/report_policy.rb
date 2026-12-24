# Plan §6.2 role matrix for reports: Analyst+ model data and create reports
# (Owner/Admin inherit), while every member with an active membership reads
# reports (Viewer read, R-01 AC 1). Running a report executes a dataset
# query, so it carries the same Analyst+ gate the dataset query endpoint
# enforces — and the Q-04 executor re-checks dataset authorization on every
# run regardless.
class ReportPolicy < ApplicationPolicy
  def index? = view_reports?

  def show? = view_reports?

  def create? = model_data?

  def update? = model_data?

  def destroy? = model_data?

  def run? = model_data?

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none if user.nil? || Current.organization.nil?

      scope.where(organization_id: Current.organization.id)
    end
  end
end
