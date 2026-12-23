Sidekiq.configure_server do |config|
  config.redis = { url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0") }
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
