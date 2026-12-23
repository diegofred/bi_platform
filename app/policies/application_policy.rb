# Base policy implementing the role matrix of plan §6.2:
#
#   Owner   — full control of the organization
#   Admin   — manages users, sources and resources
#   Analyst — models data and creates reports
#   Viewer  — reads shared dashboards and reports
#
# The role is always resolved server-side from the user's active membership
# in the current tenant (Current.organization, set by TenantContext) — never
# from anything the browser sent. Actions deny by default: every resource
# policy opts in explicitly, so a forgotten override fails closed.
class ApplicationPolicy
  attr_reader :user, :record

  def initialize(user, record)
    @user = user
    @record = record
  end

  # -- Role helpers (plan §6.2 matrix) -------------------------------------

  def owner? = role == "owner"

  def admin? = role == "admin"

  def analyst? = role == "analyst"

  def viewer? = role == "viewer"

  # Admin manages users (member management).
  def manage_members? = owner? || admin?

  # Admin manages sources and resources.
  def manage_resources? = owner? || admin?

  # Admin manages organization-level connector settings (D-07: the connector
  # host allowlist lives in Organization settings).
  def manage_connector_settings? = owner? || admin?

  # Analyst models data and creates reports (admins and owners inherit this).
  def model_data? = owner? || admin? || analyst?

  # Everyone with an active membership reads shared dashboards and reports.
  def view_reports? = role.present?

  # -- Default actions: deny everything (fail closed) ----------------------

  def index? = false

  def show? = false

  def create? = false

  def new? = create?

  def update? = false

  def edit? = update?

  def destroy? = false

  class Scope
    def initialize(user, scope)
      @user = user
      @scope = scope
    end

    # Fail-closed default: without a resolved tenant, no records at all.
    def resolve = @scope.none

    attr_reader :user, :scope
  end

  private

    # The current user's active membership role in the tenant context.
    def role
      return if user.nil? || Current.organization.nil?

      @role ||= user.memberships.active.find_by(organization_id: Current.organization.id)&.role
    end
end
