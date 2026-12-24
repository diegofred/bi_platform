# frozen_string_literal: true

# H-03 — per-organization concurrency cap on the query endpoints (AC 2).
# Controllers opt in per action, because the cap applies only to actions
# that execute queries:
#
#   include QueryConcurrencyLimit
#   around_action :enforce_query_concurrency, only: :create   # or :run
#
# The filter must be registered in the controller (not ApplicationController)
# so it runs after the tenant context is resolved: Current.organization is
# the server-side org (T-02), never a client-sent identifier. The slot is
# released in an ensure, so exceptions and early returns cannot leak it.
module QueryConcurrencyLimit
  extend ActiveSupport::Concern

  private

    def enforce_query_concurrency
      limiter = RateLimits::ConcurrencyLimiter.new(
        organization_id: Current.organization.id,
        limit: RateLimits::QUERY_CONCURRENCY_PER_ORG
      )
      return query_rate_limited unless limiter.acquire

      yield
    ensure
      limiter&.release
    end

    # Same stable code + safe message shape as the other 429s (§15.2). The
    # request is rejected before any resource is touched, so Pundit's
    # after_action verification is explicitly skipped for this path.
    def query_rate_limited
      skip_authorization
      message = "too many concurrent queries for this organization, try again later"
      if request.format.json?
        render json: { error: { code: "rate_limited", message: message } }, status: :too_many_requests
      else
        redirect_back fallback_location: root_path, alert: message
      end
    end
end
