Sidekiq.configure_server do |config|
  config.redis = { url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0") }
  # H-02 — per-job correlation id, queue-depth/duration metrics and
  # error-tracker reporting for the worker process. Registered after the
  # Rails app has booted so the app/ middleware constant is autoloadable;
  # Sidekiq starts polling only after that.
  Rails.application.config.after_initialize do
    config.server_middleware do |chain|
      chain.add Sidekiq::JobCorrelationMiddleware
    end
  end
  # I-09 — the ingestion pipeline jobs own their retry policy through
  # ActiveJob (IngestionReliable: exponential backoff, 3 attempts,
  # dead-letter), so Sidekiq's own retry machinery only sees failures that
  # bypass ActiveJob's handlers. Capping it keeps any such crash from being
  # retried Sidekiq's default 25 times.
  config[:max_retries] = 3
end

Sidekiq.configure_client do |config|
  config.redis = { url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0") }
end
