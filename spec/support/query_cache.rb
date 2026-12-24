# Q-05 — the query cache uses its own logical Redis DB in tests (db 15) so a
# suite run never sees entries from development or from a previous run. The
# flush runs before every example: cheap (one command against local Redis)
# and it keeps cache-hit assertions deterministic.
RSpec.configure do |config|
  config.before do
    QueryEngine::CacheManager.flush_test_cache
  rescue Redis::BaseError, RedisClient::Error
    nil
  end
end
