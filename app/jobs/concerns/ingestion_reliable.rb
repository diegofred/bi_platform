# I-09 — Cross-cutting reliability policy for the ingestion pipeline jobs
# (plan §9.1): one concern declares the whole policy, so it is not per-job
# code. The pipeline jobs (IngestDataTableJob, NormalizeIngestionBatchJob)
# include it; the entry-point jobs (SyncDataSourceJob, CsvUploadIngestionJob)
# keep their fail-fast behavior because their failures are validation and
# lock outcomes, not transient I/O.
#
# * Retry: a failing stage is retried with exponential backoff
#   (wait = BASE_BACKOFF_S * executions², i.e. ~5s then ~20s) for at most
#   MAX_ATTEMPTS executions, the original run included. While the batch is
#   being retried it stays running, so the I-02 lock keeps duplicate syncs
#   of the same table out.
# * Dead-letter: after the last attempt the batch is moved to the terminal
#   `failed` state through the Orchestrator (sanitized error, staging
#   discarded, sync finalized), so every terminal failure is visible in the
#   sync history with a safe error summary (AC 1, AC 4).
# * Cancellation: `assert_not_cancelled!` is called by the pipeline between
#   batches and at stage boundaries; a cancelled batch/sync stops the load
#   and the job is discarded without retrying — the orchestrator has
#   already recorded the cancelled batch (AC 2).
# * Duplicate protection: a second sync of the same source/table while one
#   is active is rejected by the I-02 database lock — the lock is the
#   idempotency mechanism, so no Sidekiq uniqueness plugin is introduced
#   (AC 3).
module IngestionReliable
  extend ActiveSupport::Concern

  MAX_ATTEMPTS = 3
  BASE_BACKOFF_S = 5

  class_methods do
    # Declares the reliability policy for one pipeline stage; the stage name
    # is recorded on the batch's error details at dead-letter time.
    def ingestion_reliable(stage)
      retry_on StandardError,
               wait: ->(executions) { BASE_BACKOFF_S * executions**2 },
               attempts: MAX_ATTEMPTS do |job, error|
        IngestionReliable.dead_letter!(job, error, stage)
      end
      # Declared after retry_on: handlers are searched bottom-up, so a
      # cancellation is discarded, never retried.
      discard_on Ingestion::Cancelled do |job, error|
        Rails.logger.info(
          "[#{job.class.name}] batch=#{job.arguments.first} cancelled: #{error.message}"
        )
      end
    end
  end

  module_function

  # Cooperative cancellation check (AC 2): the batch's and its sync's
  # statuses are re-read from the database, so a cancellation that happened
  # while the load was running is seen before the next batch is written.
  def cancelled?(batch)
    IngestionBatch.where(id: batch.id).pick(:status) == "cancelled" ||
      SyncJob.where(id: batch.sync_job_id).pick(:status) == "cancelled"
  end

  def assert_not_cancelled!(batch)
    raise Ingestion::Cancelled, "ingestion was cancelled" if cancelled?(batch)
  end

  # Terminal dead-letter (AC 1): the last attempt failed, so the batch
  # leaves the active state for good. The Orchestrator records the
  # sanitized error, discards the staging table and finalizes the sync.
  def dead_letter!(job, error, stage)
    batch = IngestionBatch.find_by(id: job.arguments.first)
    return if batch.nil? || batch.terminal?

    Ingestion::Orchestrator.fail_batch!(batch, error, stage: stage)
  end
end
