# I-04 — Stage 1 of the full-refresh pipeline (plan §9.1 steps 7–9): runs
# Ingestion::Orchestrator.extract_and_stage! for one batch (extract → raw →
# staging, counters persisted) and enqueues the normalize/publish stage. The
# organization is re-resolved server-side from the batch record (T-02 rule);
# terminal batches are a no-op, so a retried perform cannot double-ingest.
#
# I-09 — the job carries the IngestionReliable policy: a failing stage is
# retried with exponential backoff and dead-letters the batch after the last
# attempt, so the error is only logged (sanitized) and re-raised here.
class IngestDataTableJob < ApplicationJob
  include IngestionReliable

  ingestion_reliable Ingestion::Orchestrator::STAGE_EXTRACT

  queue_as :default

  def perform(ingestion_batch_id)
    batch = IngestionBatch.find_by(id: ingestion_batch_id)
    return if batch.nil? || batch.terminal?

    # I-08 — Current.organization is set alongside the server-side
    # re-resolution (T-02), so the tenant context spans the whole pipeline:
    # the connector layer reads the organization's connector host allowlist
    # from it (D-07). Nothing else consumes it here.
    Current.organization = TenantContext.resolve_organization!(batch.organization_id)
    Ingestion::Orchestrator.extract_and_stage!(batch)
    NormalizeIngestionBatchJob.perform_later(batch.id)
  rescue StandardError => e
    # The log line stays free of secret material; the retry/dead-letter
    # policy (IngestionReliable) owns what happens to the failure.
    Rails.logger.error(
      "[IngestDataTableJob] batch=#{ingestion_batch_id} attempt failed: #{safe_message(batch, e)}"
    )
    raise
  end

  private

    def safe_message(batch, error)
      secrets = batch&.data_source&.credentials
      secrets = secrets.is_a?(Hash) ? secrets.values.map(&:to_s) : []
      Connectors::ConnectionGuard.sanitize(error.message.to_s, secrets: secrets).first(500)
    end
end
