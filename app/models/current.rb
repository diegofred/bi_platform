class Current < ActiveSupport::CurrentAttributes
  attribute :session, :organization
  # H-02 — the correlation id of the request or job running on this thread:
  # set per request by CorrelationIdMiddleware, propagated to spawned jobs
  # by ApplicationJob#serialize and to plain Sidekiq jobs by
  # Sidekiq::JobCorrelationMiddleware; the JSON log formatter attaches it
  # to every log record (plan §21.3).
  attribute :correlation_id
  delegate :user, to: :session, allow_nil: true
end
