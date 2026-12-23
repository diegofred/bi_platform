# I-04 — Stage 2 of the full-refresh pipeline (plan §9.1 steps 9–12):
# validates the staged batch (BatchPublisher refuses a partial or
# unaccounted batch), publishes it atomically into the analytics layer,
# updates the source/DataTable state, hits the query-cache invalidation hook
# (no-op until Q-05) and folds the outcome into the parent SyncJob. The
# organization is re-resolved server-side from the batch record (T-02 rule);
# terminal batches are a no-op, so a retried perform cannot double-publish.
class NormalizeIngestionBatchJob < ApplicationJob
  queue_as :default

  def perform(ingestion_batch_id)
    batch = IngestionBatch.find_by(id: ingestion_batch_id)
    return if batch.nil? || batch.terminal?

    # I-08 — same tenant-context completion as IngestDataTableJob: the
    # re-resolved organization becomes Current.organization for the whole
    # pipeline (the connector layer reads the host allowlist from it).
    Current.organization = TenantContext.resolve_organization!(batch.organization_id)
    Ingestion::Orchestrator.publish!(batch)
  rescue StandardError => e
    # The orchestrator already marked the batch failed and recorded the
    # sanitized error on it; the log line stays free of secret material.
    Rails.logger.error(
      "[NormalizeIngestionBatchJob] batch=#{ingestion_batch_id} failed: #{safe_message(batch, e)}"
    )
  end

  private

    def safe_message(batch, error)
      secrets = batch&.data_source&.credentials
      secrets = secrets.is_a?(Hash) ? secrets.values.map(&:to_s) : []
      Connectors::ConnectionGuard.sanitize(error.message.to_s, secrets: secrets).first(500)
    end
end
