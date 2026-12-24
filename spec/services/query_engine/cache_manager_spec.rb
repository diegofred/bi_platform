require "rails_helper"

RSpec.describe QueryEngine::CacheManager do
  let(:organization) { create(:organization) }
  let(:other_organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization, name: "Sales") }
  let(:twin_dataset) { create(:dataset, :with_items_schema, organization: other_organization, name: "Sales") }

  # FieldAuthorizer shares dataset_resolver.rb and PolicyAuthorizer shares
  # executor.rb (Zeitwerk lazy load): touching their files' primary constants
  # makes both resolvable for the examples below.
  before do
    create(:membership, user: user, organization: organization, role: "analyst")
    QueryEngine::DatasetResolver
    QueryEngine::Executor
  end

  # The definition is derived from the dataset (its slug), so the twin
  # organization's identically named dataset produces an identical payload —
  # exactly the collision plan §19.2 case 1 warns about.
  def definition_for(target)
    QueryEngine::Definition.new({ "dataset" => target.slug, "dimensions" => [ "name" ] })
  end

  # A distinctive block result so a wrongly shared entry is visible.
  def store(dataset:, definition:, organization:, result_label:, user: nil, authorizer: nil, max_rows: nil)
    described_class.fetch_or_execute(
      definition: definition, dataset: dataset, organization: organization,
      user: user, authorizer: authorizer, max_rows: max_rows
    ) do
      { columns: [], rows: [ [ result_label ] ], row_count: 1, truncated: false }
    end
  end

  describe "tenant-scoped keys (AC 1, plan §19.2 case 1)" do
    it "never shares an entry between organizations with identically named datasets" do
      result_a, hit_a = store(dataset: dataset, definition: definition_for(dataset),
                              organization: organization, result_label: "org-a")
      result_b, hit_b = store(dataset: twin_dataset, definition: definition_for(twin_dataset),
                              organization: other_organization, result_label: "org-b")

      expect(hit_a).to be(false)
      expect(hit_b).to be(false)
      expect(result_b[:rows]).to eq([ [ "org-b" ] ])
      expect(described_class.count_for_dataset(dataset)).to eq(1)
      expect(described_class.count_for_dataset(twin_dataset)).to eq(1)
    end

    it "serves the second identical query from the cache within the TTL (AC 2)" do
      store(dataset: dataset, definition: definition_for(dataset),
            organization: organization, result_label: "first")

      result, hit = store(dataset: dataset, definition: definition_for(dataset),
                          organization: organization, result_label: "second")

      expect(hit).to be(true)
      expect(result[:rows]).to eq([ [ "first" ] ])
    end

    it "expires an entry after its TTL" do
      key = described_class.send(:key_for, definition: definition_for(dataset), dataset: dataset,
                                 organization: organization, user: nil, authorizer: nil, max_rows: nil)
      described_class.redis.setex(key, 1, { "columns" => [], "rows" => [], "row_count" => 0,
                                            "truncated" => false }.to_json)

      sleep 1.05
      result, hit = store(dataset: dataset, definition: definition_for(dataset),
                          organization: organization, result_label: "fresh")

      expect(hit).to be(false)
      expect(result[:rows]).to eq([ [ "fresh" ] ])
    end
  end

  describe "key components (plan §14.2)" do
    it "treats payloads that differ only in key order as one definition" do
      store(dataset: dataset, definition: definition_for(dataset),
            organization: organization, result_label: "one")

      reordered = QueryEngine::Definition.new({ "dimensions" => [ "name" ], "dataset" => dataset.slug })
      _, hit = store(dataset: dataset, definition: reordered,
                     organization: organization, result_label: "two")

      expect(hit).to be(true)
    end

    it "keys a different max_rows separately (it alters the result)" do
      store(dataset: dataset, definition: definition_for(dataset), organization: organization,
            result_label: "unbounded", max_rows: 1000)

      _, hit = store(dataset: dataset, definition: definition_for(dataset), organization: organization,
                     result_label: "capped", max_rows: 5)

      expect(hit).to be(false)
    end

    it "keys a new successful materialization separately (the data version changed)" do
      store(dataset: dataset, definition: definition_for(dataset),
            organization: organization, result_label: "before")
      DatasetMaterialization.create!(dataset: dataset, dataset_version: dataset.current_version,
                                     status: "succeeded", started_at: Time.current,
                                     completed_at: Time.current)

      _, hit = store(dataset: dataset, definition: definition_for(dataset),
                     organization: organization, result_label: "after")

      expect(hit).to be(false)
    end
  end

  describe "permission context (AC 4)" do
    it "does not serve an entry cached for another role" do
      authorizer = QueryEngine::PolicyAuthorizer.new(user)
      store(dataset: dataset, definition: definition_for(dataset), organization: organization,
            result_label: "analyst", user: user, authorizer: authorizer)

      user.memberships.find_by(organization: organization).update!(role: "admin")
      _, hit = store(dataset: dataset, definition: definition_for(dataset), organization: organization,
                     result_label: "admin", user: user, authorizer: authorizer)

      expect(hit).to be(false)
    end

    it "does not serve an entry cached for a member to a user whose membership was revoked" do
      authorizer = QueryEngine::PolicyAuthorizer.new(user)
      store(dataset: dataset, definition: definition_for(dataset), organization: organization,
            result_label: "analyst", user: user, authorizer: authorizer)

      user.memberships.find_by(organization: organization).destroy!
      _, hit = store(dataset: dataset, definition: definition_for(dataset), organization: organization,
                     result_label: "revoked", user: user, authorizer: authorizer)

      expect(hit).to be(false)
    end

    it "does not share entries between the allow-all authorizer and a policy authorizer" do
      store(dataset: dataset, definition: definition_for(dataset), organization: organization,
            result_label: "allow-all", user: user, authorizer: QueryEngine::FieldAuthorizer::ALLOW_ALL)

      _, hit = store(dataset: dataset, definition: definition_for(dataset), organization: organization,
                     result_label: "policy", user: user,
                     authorizer: QueryEngine::PolicyAuthorizer.new(user))

      expect(hit).to be(false)
    end
  end

  describe "invalidation" do
    before { store(dataset: dataset, definition: definition_for(dataset), organization: organization, result_label: "cached") }

    it "deletes every entry of the dataset (all versions and definitions)" do
      expect(described_class.invalidate_dataset!(dataset)).to eq(1)
      expect(described_class.count_for_dataset(dataset)).to eq(0)
    end

    it "deletes every entry of the organization without touching other organizations" do
      store(dataset: twin_dataset, definition: definition_for(twin_dataset),
            organization: other_organization, result_label: "other")

      described_class.invalidate_organization!(organization)

      expect(described_class.count_for_dataset(dataset)).to eq(0)
      expect(described_class.count_for_dataset(twin_dataset)).to eq(1)
    end

    it "deletes entries only for datasets whose definitions reference the table" do
      unrelated = create(:dataset, organization: organization)
      store(dataset: unrelated,
            definition: QueryEngine::Definition.new({ "dataset" => unrelated.slug }),
            organization: organization, result_label: "unrelated")

      described_class.invalidate_data_table!(DataTable.first)

      expect(described_class.count_for_dataset(dataset)).to eq(0)
      expect(described_class.count_for_dataset(unrelated)).to eq(1)
    end
  end

  describe "degradation (the engine works uncached)" do
    it "executes and returns the result when Redis is unavailable" do
      allow(described_class).to receive(:redis).and_raise(Redis::BaseError)

      result, hit = store(dataset: dataset, definition: definition_for(dataset),
                          organization: organization, result_label: "live")

      expect(hit).to be(false)
      expect(result[:rows]).to eq([ [ "live" ] ])
    end

    it "does not raise when invalidation hits a Redis outage" do
      allow(described_class).to receive(:redis).and_raise(Redis::BaseError)

      expect(described_class.invalidate_dataset!(dataset)).to eq(0)
    end
  end
end
