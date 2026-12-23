# S-02 — Dimensions are the analyst's semantic vocabulary, so the same role
# gating as datasets applies (plan §6.2: Analyst models data). The role is
# resolved server-side by ApplicationPolicy from the active membership in
# Current.organization.
class DimensionPolicy < ApplicationPolicy
  def index? = model_data?

  def create? = model_data?

  def update? = model_data?

  def destroy? = model_data?

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none if user.nil? || Current.organization.nil?

      scope.where(organization_id: Current.organization.id)
    end
  end
end
