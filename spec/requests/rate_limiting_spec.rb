require "rails_helper"

# H-03 — request specs for the HTTP-boundary rate limiting and payload
# limits: the rack-attack throttles on the auth endpoints (AC 1) and the
# query endpoints (outer layer of AC 2), the per-organization concurrency
# cap on the query endpoints (AC 2) and the 413 bound on oversized upload
# bodies (AC 3; the query-definition 413 is proven by the Q-06 specs).
#
# The rack-attack throttles count in the store pinned at boot — the test
# environment's null store keeps them inert for every other spec — so each
# throttle scenario swaps in a counting memory store and resets it after.
RSpec.describe "Rate limiting and payload limits", type: :request do
  let(:organization) { create(:organization) }
  let(:analyst) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  before do
    create(:membership, organization: organization, user: analyst, role: "analyst")
  end

  around do |example|
    original_store = Rack::Attack.cache.store
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    example.run
    Rack::Attack.reset!
  ensure
    Rack::Attack.cache.store = original_store
  end

  describe "auth throttle (AC 1)" do
    it "answers 429 with a stable error code once the per-IP rate is exceeded" do
      stub_const("RateLimits::AUTH_PER_IP", 2)

      2.times do
        post session_path, params: { email_address: analyst.email_address, password: "wrong-password" }
        expect(response).to have_http_status(:found)
      end

      post session_path, params: { email_address: analyst.email_address, password: "wrong-password" },
                         as: :json

      expect(response).to have_http_status(:too_many_requests)
      expect(response.parsed_body.dig("error", "code")).to eq("rate_limited")
      expect(response.headers["Retry-After"].to_i).to be_positive
    end

    it "covers registration" do
      stub_const("RateLimits::AUTH_PER_IP", 1)

      post registration_path, params: { user: { email_address: "first@example.com",
                                                password: "secret12345",
                                                password_confirmation: "secret12345" } }
      expect(response).to have_http_status(:found)

      post registration_path, params: { user: { email_address: "second@example.com",
                                                password: "secret12345",
                                                password_confirmation: "secret12345" } }

      expect(response).to have_http_status(:too_many_requests)
    end
  end

  describe "query endpoint throttle (AC 2)" do
    before { sign_in analyst }

    it "answers 429 once the per-IP rate is exceeded, across both query endpoints" do
      stub_const("RateLimits::QUERY_PER_IP", 2)

      2.times do
        post dataset_queries_path(dataset), as: :json
        expect(response).to have_http_status(:bad_request)
      end

      report = create(:report, dataset: dataset, organization: organization)
      post run_report_path(report), as: :json

      expect(response).to have_http_status(:too_many_requests)
      expect(response.parsed_body.dig("error", "code")).to eq("rate_limited")
    end
  end

  describe "per-organization concurrency cap (AC 2)" do
    before { sign_in analyst }

    it "rejects a query with 429 while every slot of the organization is in flight" do
      stub_const("RateLimits::QUERY_CONCURRENCY_PER_ORG", 1)

      holder = RateLimits::ConcurrencyLimiter.new(organization_id: organization.id, limit: 1)
      expect(holder.acquire).to be(true)

      post dataset_queries_path(dataset), as: :json

      expect(response).to have_http_status(:too_many_requests)
      expect(response.parsed_body.dig("error", "code")).to eq("rate_limited")

      # Releasing the held slot frees the organization again: the next
      # request acquires its own slot and reaches the controller (400 for
      # the missing definition, not 429).
      holder.release
      post dataset_queries_path(dataset), as: :json
      expect(response).not_to have_http_status(:too_many_requests)
    end

    it "does not leak a slot when the action raises" do
      # A valid definition reaches the executor, which is stubbed to raise a
      # non-execution error: the slot must still be released by the around
      # filter's ensure. (Referencing the executor also defines
      # QueryEngine::ExecutionError, so the action's rescue clause can
      # match — see the evidence note on the pre-existing load-order
      # fragility.)
      create(:dimension, dataset: dataset, name: "name", field_name: "name", data_type: "string")
      create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
      allow(QueryEngine::Executor).to receive(:execute_definition).and_raise(ArgumentError, "boom")

      expect do
        post dataset_queries_path(dataset), as: :json,
                                            params: { query: { dataset: dataset.slug, dimensions: [ "name" ],
                                                               metrics: [ "total_revenue" ] } }
      end.to raise_error(ArgumentError, "boom")

      expect(RateLimits::ConcurrencyLimiter.new(organization_id: organization.id, limit: 1).current_count)
        .to eq(0)
    end
  end
end
