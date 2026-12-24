module QueryEngine
  # Q-05 — the query cache (plan §14): normalized Query Engine results cached in
  # Redis with tenant-scoped keys and explicit invalidation hooks.
  #
  # Key shape (plan §14.2 — the key must carry, at minimum, organization,
  # dataset and version, the normalized definition, the relevant permission
  # context, the data/materialization version, and every parameter that alters
  # the result):
  #
  #   bi:qe:v1:org<org_id>:ds<dataset_id>:v<definition_version>:m<materialization_id>
  #     :r<role>:q<definition_digest>:mr<max_rows>
  #
  # Two organizations querying identically named datasets therefore never share
  # an entry (plan §19.2 case 1), a role change moves the user to a fresh key
  # (no stale elevated results), and a materialization refresh or a definition
  # change is covered both by the key components and by the explicit
  # invalidation hooks below.
  #
  # Degradation contract: the engine works uncached. Any Redis failure is
  # swallowed (read → miss, write/invalidation → skipped) so a cache outage can
  # never break a query; nothing but ids and digests is ever stored or logged.
  class CacheManager
    KEY_PREFIX = "bi:qe:v1"
    DEFAULT_TTL_S = 300

    class << self
      # Returns [result, cache_hit]. On a miss the block executes and its
      # normalized result (ResultFormatter shape) is stored for the TTL; on a
      # hit the stored result is restored. A nil block result is not cached.
      def fetch_or_execute(definition:, dataset:, organization:, user: nil,
                           authorizer: nil, max_rows: nil, ttl_s: default_ttl_s, &execution)
        key = key_for(definition: definition, dataset: dataset, organization: organization,
                      user: user, authorizer: authorizer, max_rows: max_rows)
        cached = read(key)
        return [ restore(cached), true ] if cached

        result = execution.call
        write(key, result, ttl_s) if result
        [ result, false ]
      end

      # Deletes every entry of one dataset (all versions, definitions, roles).
      # Returns the number of deleted entries.
      def invalidate_dataset!(dataset)
        delete_matching("#{KEY_PREFIX}:org#{dataset.organization_id}:ds#{dataset.id}:*")
      end

      def invalidate_organization!(organization)
        delete_matching("#{KEY_PREFIX}:org#{organization.id}:*")
      end

      # Ingestion hook (I-04's declared Q-05 hook): the analytics content of a
      # source table changed, so every dataset of the organization whose
      # definition references it is invalidated.
      def invalidate_data_table!(data_table)
        Dataset.where(organization_id: data_table.organization_id).find_each do |dataset|
          next unless dataset.definition_source_table_ids.include?(data_table.id)

          invalidate_dataset!(dataset)
        end
        nil
      end

      # Introspection for ops/specs: how many entries a dataset currently has.
      def count_for_dataset(dataset)
        matching_keys("#{KEY_PREFIX}:org#{dataset.organization_id}:ds#{dataset.id}:*").count
      end

      def redis
        @redis ||= Redis.new(url: redis_url, db: redis_db)
      end

      def default_ttl_s
        Integer(ENV.fetch("QUERY_CACHE_TTL_S", DEFAULT_TTL_S))
      end

      # The cache is on unless explicitly disabled (QUERY_CACHE_ENABLED=false);
      # a Redis outage degrades to uncached, it never disables the engine.
      def enabled?
        ENV["QUERY_CACHE_ENABLED"] != "false"
      end

      # Test support: a dedicated logical DB so suite runs never see entries
      # from development or from a previous run.
      def flush_test_cache
        return unless Rails.env.test?

        redis.flushdb
        nil
      end

      private

      def key_for(definition:, dataset:, organization:, user:, authorizer:, max_rows:)
        [
          KEY_PREFIX,
          "org#{organization.id}",
          "ds#{dataset.id}",
          "v#{dataset.current_version}",
          "m#{materialization_version(dataset)}",
          "r#{permission_context(user, authorizer, organization)}",
          "q#{definition_digest(definition)}",
          "mr#{max_rows}"
        ].join(":")
      end

      # The data version (plan §14.2): the newest successful materialization
      # of the dataset. A refresh that replaces content without a definition
      # change moves the key; view datasets are live and carry no data version
      # (their staleness is bounded by the TTL and the ingestion hook).
      def materialization_version(dataset)
        dataset.dataset_materializations.where(status: "succeeded").order(:id).last&.id || 0
      end

      # The membership role is the permission context (plan §6.2: the role
      # matrix decides what a user may see). A user without a membership gets
      # a distinct context, so a revoked membership can never be served an
      # entry cached for a member. The default allow-all authorizer (used by
      # internal/service callers) carries no permission distinction; it is
      # matched by class name because FieldAuthorizer shares
      # dataset_resolver.rb and may not be loaded yet (Zeitwerk lazy load).
      def permission_context(user, authorizer, organization)
        return "allow_all" if user.nil? || authorizer.nil? ||
                              authorizer.class.name == "QueryEngine::FieldAuthorizer"

        user.memberships.find_by(organization: organization)&.role || "none"
      end

      def definition_digest(definition)
        Digest::SHA256.hexdigest(canonical_json(definition.raw))
      end

      # Canonical JSON: hash keys sorted recursively, so two payloads that
      # differ only in key order share one entry.
      def canonical_json(value)
        case value
        when Hash then "{#{value.sort_by { |k, _| k.to_s }.map { |k, v| "#{k.to_s.to_json}:#{canonical_json(v)}" }.join(',')}}"
        when Array then "[#{value.map { |item| canonical_json(item) }.join(',')}]"
        else value.to_json
        end
      end

      def read(key)
        raw = redis.get(key)
        JSON.parse(raw) if raw
      rescue Redis::BaseError, RedisClient::Error, JSON::ParserError
        nil
      end

      def write(key, result, ttl_s)
        payload = {
          "columns" => result[:columns].map(&:stringify_keys),
          "rows" => result[:rows],
          "row_count" => result[:row_count],
          "truncated" => result[:truncated]
        }
        redis.setex(key, ttl_s, JSON.generate(payload))
        nil
      rescue Redis::BaseError, RedisClient::Error
        nil
      end

      # Restores the ResultFormatter column shape (symbol keys).
      def restore(cached)
        {
          columns: cached["columns"].map(&:symbolize_keys),
          rows: cached["rows"],
          row_count: cached["row_count"],
          truncated: cached["truncated"]
        }
      end

      def delete_matching(pattern)
        keys = matching_keys(pattern)
        redis.del(*keys) unless keys.empty?
        keys.size
      rescue Redis::BaseError, RedisClient::Error
        0
      end

      def matching_keys(pattern)
        redis.scan_each(match: pattern, count: 100).to_a
      rescue Redis::BaseError, RedisClient::Error
        []
      end

      def redis_url
        ENV.fetch("REDIS_URL", "redis://localhost:6379/0")
      end

      # The query cache keeps its own logical DB, separate from Sidekiq's (db
      # 0); tests use db 15 so suite runs are isolated from development data.
      def redis_db
        Integer(ENV.fetch("QUERY_CACHE_REDIS_DB") { Rails.env.test? ? 15 : 1 })
      end
    end
  end
end
