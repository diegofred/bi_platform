# H-02 — per-request correlation id (plan §21.3). ActionDispatch::RequestId
# has already resolved the incoming X-Request-Id header (or generated one)
# by the time this runs, so a request and everything it logs share the id
# the caller can correlate against. The id lives in the Current context,
# which the Rails executor resets around each request, and is propagated to
# spawned jobs by ApplicationJob#serialize.
class CorrelationIdMiddleware
  def initialize(app)
    @app = app
  end

  def call(env)
    Current.correlation_id = env["action_dispatch.request_id"].presence || SecureRandom.uuid
    @app.call(env)
  end
end
