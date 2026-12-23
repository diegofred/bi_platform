class TenantContextsController < ApplicationController
  def show
    render json: { organization_id: Current.organization&.id }
  end

  def create
    organization = TenantContext.resolve_organization!(params[:organization_id])

    unless Current.user.memberships.active.exists?(organization_id: organization.id)
      return head :forbidden
    end

    cookies.signed[:organization_id] = organization.id
    redirect_to root_path, notice: "Switched to organization \"#{organization.name}\"."
  end
end
