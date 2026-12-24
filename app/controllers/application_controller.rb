class ApplicationController < ActionController::Base
  include Authentication
  include TenantContext
  include Pundit::Authorization
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  # Pundit resolves the policy user from the authenticated session (Rails 8
  # auth keeps the user in Current, there is no current_user method).
  def pundit_user
    Current.user
  end

  # Plan §6.2: hiding buttons in the UI is not authorization — every denied
  # operation is also rejected here, with a safe generic message (§15.2).
  rescue_from Pundit::NotAuthorizedError do
    message = "You are not allowed to perform this action."
    if request.format.json?
      render json: { error: { code: "forbidden", message: message } }, status: :forbidden
    else
      redirect_back fallback_location: root_path, alert: message
    end
  end

  private

    # H-01 — the single audit entry point for controller flows: organization
    # and user come from the server-side Current context only, never from
    # client input. Recording is best-effort (Audit::Recorder never raises).
    def record_audit(action, resource, metadata = {})
      Audit::Recorder.record(
        organization: Current.organization, user: Current.user,
        action: action, resource: resource, metadata: metadata
      )
    end
end
