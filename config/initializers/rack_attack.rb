# frozen_string_literal: true

# H-03 — rate limiting at the HTTP boundary (plan §20.1, handoff H-03).
# Uniform, env-configurable defaults for every organization (recorded
# decision default, plan §25.2 #8): the MVP has no per-plan limit tiers.
#
# Layers:
#   * Auth endpoints (session/registration/password) — throttled per IP:
#     the outer defense against credential stuffing and registration spam
#     (the controllers keep their own Rails rate_limit as inner defense).
#   * Query endpoints (dataset queries, report runs) — throttled per IP as
#     the outer layer; the per-user budget is enforced in the controller
#     (Datasets::QueriesController) where the authenticated user is known,
#     and the per-organization concurrency cap is enforced by
#     RateLimits::ConcurrencyLimiter.
#
# The rack-attack railtie appends the middleware at the end of the stack
# (after ActionDispatch::RemoteIp and the session store), so request.ip
# respects trusted-proxy resolution. The cache store is Rails.cache pinned
# at boot: the test environment's null store keeps the throttles inert
# unless a spec swaps in a counting store.

module RateLimits
  AUTH_PER_IP = Integer(ENV.fetch("AUTH_RATE_LIMIT_PER_IP", 30))
  AUTH_WINDOW_SECONDS = Integer(ENV.fetch("AUTH_RATE_WINDOW_SECONDS", 60))
  QUERY_PER_USER = Integer(ENV.fetch("QUERY_RATE_LIMIT", 120))
  QUERY_WINDOW_SECONDS = Integer(ENV.fetch("QUERY_RATE_WINDOW_SECONDS", 60))
  QUERY_PER_IP = Integer(ENV.fetch("QUERY_RATE_LIMIT_PER_IP", 120))
  QUERY_CONCURRENCY_PER_ORG = Integer(ENV.fetch("QUERY_CONCURRENCY_LIMIT_PER_ORG", 8))

  AUTH_PATHS = [ "/session", "/registration", "/passwords" ].freeze

  def self.auth_request?(request)
    request.post? && AUTH_PATHS.include?(normalized_path(request))
  end

  def self.query_request?(request)
    return false unless request.post?

    path = normalized_path(request)
    path.match?(%r{\A/datasets/\d+/queries\z}) || path.match?(%r{\A/reports/\d+/run\z})
  end

  def self.normalized_path(request)
    request.path.sub(/\.\w+\z/, "")
  end
end

Rack::Attack.cache.store = Rails.cache

Rack::Attack.throttle("auth/ip", limit: ->(_request) { RateLimits::AUTH_PER_IP },
                             period: ->(_request) { RateLimits::AUTH_WINDOW_SECONDS }) do |request|
  RateLimits.auth_request?(request) ? request.ip : nil
end

Rack::Attack.throttle("query/ip", limit: ->(_request) { RateLimits::QUERY_PER_IP },
                                 period: ->(_request) { RateLimits::QUERY_WINDOW_SECONDS }) do |request|
  RateLimits.query_request?(request) ? request.ip : nil
end

# §15.2 error shape: a stable code + safe message; the throttled request
# never reveals which limit fired beyond the generic message. HTML flows
# get a minimal page (the controllers' own throttles keep their redirects).
Rack::Attack.throttled_responder = lambda do |request|
  match_data = request.env["rack.attack.match_data"]
  retry_after = (match_data[:period] - (match_data[:epoch_time] % match_data[:period])).ceil
  if ActionDispatch::Request.new(request.env).format.json?
    [ 429, { "Content-Type" => "application/json", "Retry-After" => retry_after.to_s },
     [ { error: { code: "rate_limited", message: "too many requests, try again later" } }.to_json ] ]
  else
    [ 429, { "Content-Type" => "text/html; charset=utf-8", "Retry-After" => retry_after.to_s },
     [ "<!doctype html><html><body><p>Too many requests, try again later.</p></body></html>" ] ]
  end
end
