# Plan §6.2: Analyst models data — datasets are the analyst's modeling unit,
# so Owner/Admin/Analyst may act on them and a Viewer has no dataset surface
# in S-01 (sharing arrives with dashboards). The role is resolved
# server-side by ApplicationPolicy from the active membership in
# Current.organization.
class DatasetPolicy < ApplicationPolicy
  def index? = model_data?

  def show? = model_data?

  def create? = model_data?

  def update? = model_data?

  def destroy? = model_data?

  # S-05 — preview/validate are modeling-surface reads (sample rows and
  # validation results), so the same Analyst+ gating applies.
  def preview? = model_data?

  def validate? = model_data?

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none if user.nil? || Current.organization.nil?

      scope.where(organization_id: Current.organization.id)
    end
  end
end
