# D-05 — Runs the connector's test_connection for a data source (plan §15.1
# POST /data_sources/:id/test_connection) and records the outcome for the UI.
# Tenant access is re-validated server-side before anything runs.
class TestDataSourceConnectionJob < ApplicationJob
  include DataSourceContext

  queue_as :default

  def perform(organization_id, data_source_id, user_id)
    source = nil
    _, source = authorized_source(organization_id, data_source_id, user_id)
    return if source.nil?

    connector = Connectors::Registry.resolve(source.adapter_type)
                                    .new(source.configuration, source.credentials || {})
    connector.test_connection

    source.update!(last_tested_at: Time.current, last_test_outcome: "succeeded", last_test_error: nil)
  rescue StandardError => e
    record_test_failure(source, e) if source
  end
end
