# Policy for member management (T-03). Owner/Admin manage members; only the
# Owner may transfer ownership (grant the owner role) or remove an Owner
# membership (acceptance criteria 1 and 4).
class MembershipPolicy < ApplicationPolicy
  def index? = manage_members?

  def create? = manage_members?

  # Granting the owner role (ownership transfer) requires Owner.
  def grant_owner? = owner?

  def update? = manage_members? && (owner? || !owner_membership?)

  # Changing a role to owner (ownership transfer) requires Owner.
  def change_to_owner? = owner?

  def destroy? = manage_members? && (owner? || !owner_membership?)

  # Removing an Owner membership requires Owner.
  def remove_owner? = owner?

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none if user.nil? || Current.organization.nil?

      scope.where(organization_id: Current.organization.id)
    end
  end

  private

    def owner_membership? = record.role == "owner"
end
