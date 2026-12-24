# H-03 — the query concurrency limiter keeps its slots in a dedicated Redis
# logical DB in tests (db 14, same pattern as the Q-05 query cache's db 15).
# Flushing before every example — one cheap command against the local
# Redis — keeps cap assertions deterministic and prevents a slot leaked by
# a failing example from throttling the next one.
RSpec.configure do |config|
  config.before do
    RateLimits::ConcurrencyLimiter.flush_test_slots
  rescue Redis::BaseError, RedisClient::Error
    nil
  end
end
