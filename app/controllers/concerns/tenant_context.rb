module TenantContext
  extend ActiveSupport::Concern

  included do
    before_action :set_tenant_context
  end

  class_methods do
    def skip_tenant_context(**options)
      skip_before_action :set_tenant_context, **options
    end
  end

  class << self
    # Background jobs receive the organization_id explicitly and must
    # re-resolve it here, server-side (T-02 criterion 4). Jobs may never
    # trust a serialized record or a client-sent identifier.
    def resolve_organization!(organization_id)
      Organization.find_by(id: organization_id) ||
        raise(ActiveRecord::RecordNotFound, "Organization #{organization_id.inspect} not found")
    end
  end

  private

    def set_tenant_context
      Current.organization = resolve_organization
    end

    # Tenant resolution (plan §6.3): the tenant comes only from the signed
    # organization cookie — written by the server after membership validation
    # — and the user's own memberships, re-checked on every request. Any
    # organization_id sent by the browser as a param, plain cookie or header
    # is never trusted.
    #
    # The choice deliberately does not live in the Rails session: reading the
    # session loads it, which makes Rack re-commit the session cookie on
    # every response. A signed cookie is tamper-proof and side-effect free.
    def resolve_organization
      return if Current.user.nil?

      memberships = Current.user.memberships.active
      membership = memberships.find_by(organization_id: cookies.signed[:organization_id])
      membership ||= memberships.order(:created_at).first
      membership&.organization
    end

    # Fail-closed default scope for tenant-owned models (T-02 criterion 3):
    # without a resolved organization it must return no records at all.
    def scoped(model)
      return model.none if Current.organization.nil?

      model.where(organization_id: Current.organization.id)
    end
end
