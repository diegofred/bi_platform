# S-05 — Relationships are part of the analyst's modeling vocabulary, so the
# same role gating as datasets/dimensions/metrics applies (plan §6.2: Analyst
# models data). The role is resolved server-side by ApplicationPolicy from
# the active membership in Current.organization.
class DatasetRelationshipPolicy < ApplicationPolicy
  def create? = model_data?

  def destroy? = model_data?

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none if user.nil? || Current.organization.nil?

      scope.where(organization_id: Current.organization.id)
    end
  end
end
