# D-05 — Runs the connector's discover_schema for a data source (plan §15.1
# POST /data_sources/:id/discover_schema) and creates/refreshes DataTable
# rows (D-06 consumes them). Tenant access is re-validated server-side before
# anything runs.
class DiscoverDataSourceSchemaJob < ApplicationJob
  include DataSourceContext

  queue_as :default

  def perform(organization_id, data_source_id, user_id)
    source = nil
    _, source = authorized_source(organization_id, data_source_id, user_id)
    return if source.nil?

    connector = Connectors::Registry.resolve(source.adapter_type)
                                    .new(source.configuration, source.credentials || {})
    publish(source, connector.discover_schema)

    source.update!(last_discovery_at: Time.current, last_discovery_error: nil)
  rescue StandardError => e
    record_discovery_failure(source, e) if source
  end

  private

    # Publication is idempotent and safe against concurrent duplicate
    # discoveries (D-05 AC 4): a transaction-scoped advisory lock serializes
    # refreshes of the same source, and each row is upserted by its unique
    # (data_source, table_name) identity — a second run converges to the
    # same rows instead of duplicating them.
    def publish(source, tables)
      DataTable.transaction do
        DataTable.connection.execute(
          "SELECT pg_advisory_xact_lock(#{DataTable.connection.quote(lock_key(source.id))})"
        )
        tables.each do |description|
          DataTable.find_or_initialize_by(data_source_id: source.id, table_name: description[:name])
                   .refresh_from!(description)
        end
      end
    end

    def lock_key(source_id)
      source_id + 1_000_000
    end
end
