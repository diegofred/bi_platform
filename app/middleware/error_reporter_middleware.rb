# H-02 — unhandled-exception reporting. Sits just inside the correlation
# middleware, so any exception that escapes the application (nothing
# rescue_from-handled reaches this far) is reported to the error tracker
# with its correlation id and path, then re-raised untouched: the response
# behavior of every prior item is preserved exactly.
class ErrorReporterMiddleware
  def initialize(app)
    @app = app
  end

  def call(env)
    @app.call(env)
  rescue Exception => error
    Observability::ErrorTracker.report(
      error,
      context: { correlation_id: Current.correlation_id, path: env["PATH_INFO"],
                 request_id: env["action_dispatch.request_id"] }
    )
    raise
  end
end
