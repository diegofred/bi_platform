# frozen_string_literal: true

module RateLimits
  # H-03 — per-organization concurrency cap on the query endpoints
  # (Datasets::QueriesController#create, ReportsController#run), enforced
  # by the QueryConcurrencyLimit concern. A slot is a Redis counter with a
  # lease TTL: acquired on entry, released in an ensure, so a crashed
  # request cannot leak a slot for longer than the lease.
  #
  # A Redis outage degrades to fail-open (a query is never blocked by an
  # infrastructure failure); the rack-attack throttles still bound load.
  # The limit comes from RateLimits::QUERY_CONCURRENCY_PER_ORG
  # (QUERY_CONCURRENCY_LIMIT_PER_ORG, uniform default — plan §25.2 #8).
  class ConcurrencyLimiter
    KEY_PREFIX = "rate_limits:query_concurrency"
    LEASE_SECONDS = Integer(ENV.fetch("QUERY_CONCURRENCY_LEASE_SECONDS", 60))

    def initialize(organization_id:, limit:, lease_seconds: LEASE_SECONDS)
      @organization_id = organization_id
      @limit = limit
      @lease_seconds = lease_seconds
      @incremented = false
    end

    # Returns true when the organization has a free slot. The counter is
    # incremented either way (release balances it), so over-limit callers
    # still release cleanly.
    def acquire
      count = redis.incr(key)
      redis.expire(key, @lease_seconds)
      @incremented = true
      count <= @limit
    rescue Redis::BaseError, RedisClient::Error
      @incremented = false
      true
    end

    def release
      return unless @incremented

      @incremented = false
      count = redis.decr(key)
      # A lease that expired mid-flight can drive the count negative; the
      # key is rebuilt from zero by the next acquire.
      redis.del(key) if count.negative?
      nil
    rescue Redis::BaseError, RedisClient::Error
      nil
    end

    # Introspection for ops/specs: slots currently held by the org.
    def current_count
      Integer(redis.get(key) || 0)
    rescue Redis::BaseError, RedisClient::Error
      0
    end

    # Test support: a dedicated logical DB so suite runs never see slots
    # from development or from a previous run (same pattern as the Q-05
    # QueryEngine::CacheManager).
    def self.flush_test_slots
      return unless Rails.env.test?

      redis.flushdb
      nil
    end

    def self.redis
      @redis ||= Redis.new(url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0"), db: redis_db)
    end

    def self.redis_db
      Integer(ENV.fetch("RATE_LIMIT_REDIS_DB") { Rails.env.test? ? 14 : 2 })
    end

    private

      def redis
        self.class.redis
      end

      def key
        "#{KEY_PREFIX}:org#{@organization_id}"
      end
  end
end
