require "rails_helper"

# H-03 — unit specs for the per-organization query concurrency limiter:
# slot accounting against the real local Redis (db 14, flushed per example
# by spec/support/rate_limit_slots.rb), lease TTL, and the fail-open
# degradation on a Redis outage.
RSpec.describe RateLimits::ConcurrencyLimiter do
  let(:organization_id) { 424_242 }
  let(:limit) { 2 }
  let(:lease_seconds) { 120 }
  let(:limiter) do
    described_class.new(organization_id: organization_id, limit: limit, lease_seconds: lease_seconds)
  end
  let(:key) { "#{described_class::KEY_PREFIX}:org#{organization_id}" }

  it "acquires slots up to the limit and counts them" do
    expect(limiter.acquire).to be(true)
    expect(limiter.current_count).to eq(1)

    second = described_class.new(organization_id: organization_id, limit: limit)
    expect(second.acquire).to be(true)
    expect(limiter.current_count).to eq(2)

    third = described_class.new(organization_id: organization_id, limit: limit)
    expect(third.acquire).to be(false)
    expect(limiter.current_count).to eq(3)
  end

  it "releases a held slot" do
    expect(limiter.acquire).to be(true)
    limiter.release

    expect(limiter.current_count).to eq(0)
  end

  it "release without a prior acquire is a no-op" do
    limiter.release

    expect(limiter.current_count).to eq(0)
  end

  it "stamps the lease TTL so a crashed request cannot hold a slot forever" do
    limiter.acquire

    expect(described_class.redis.ttl(key)).to be_between(1, lease_seconds)
  end

  it "clamps a count driven negative by an expired lease back to zero" do
    limiter.acquire
    described_class.redis.set(key, 0)
    limiter.instance_variable_set(:@incremented, true)

    limiter.release

    expect(described_class.redis.exists?(key)).to be(false)
    expect(limiter.current_count).to eq(0)
  end

  it "fails open when Redis is unreachable: queries are never blocked by an outage" do
    allow(described_class).to receive(:redis).and_raise(Redis::BaseError.new("connection refused"))

    expect(limiter.acquire).to be(true)
    expect { limiter.release }.not_to raise_error
    expect(limiter.current_count).to eq(0)
  end
end
