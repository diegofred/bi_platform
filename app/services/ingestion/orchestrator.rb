module Ingestion
  # I-09 — Raised when the batch or its parent sync was cancelled while the
  # pipeline was running. The orchestrator records the cancelled batch and
  # re-raises; the job layer (IngestionReliable) discards it without
  # retrying.
  class Cancelled < StandardError; end

  # I-04 — Coordinates the per-batch pipeline of plan §9.1 on top of the
  # I-03 storage services and the I-02 lifecycle records. The two stages are
  # driven by the two pipeline jobs:
  #
  #   extract_and_stage!  (IngestDataTableJob)      extract → raw → staging
  #   publish!            (NormalizeIngestionBatchJob)  validate → publish
  #
  # Every terminal batch outcome is folded back into the batch record, the
  # source/DataTable state and the parent SyncJob (finalize_sync!), so the
  # sync history stays queryable (I-04 AC 4) and a failed batch never
  # replaces valid analytics content (plan §5.2, I-04 AC 3).
  #
  # I-09 — a stage error no longer fails the batch on the spot: it
  # propagates to the job, whose IngestionReliable policy retries it with
  # backoff and dead-letters the batch into the terminal `failed` state
  # (through fail_batch!) only after the last attempt. Cancellation is the
  # one terminal outcome the orchestrator records itself, because it must
  # not be retried.
  class Orchestrator
    STAGE_EXTRACT = "extract"
    STAGE_PUBLISH = "publish"

    class << self
      # Stage 1: extract the source table into raw + staging and persist the
      # counters. A pending batch is started; a running batch is a retry of
      # an interrupted run (the Importer restarts it from a clean table set);
      # a terminal batch is a no-op (idempotent on retry). Other errors
      # propagate to the job for the I-09 retry policy.
      def extract_and_stage!(batch)
        IngestionReliable.assert_not_cancelled!(batch)
        batch.start! if batch.status == "pending"
        Importer.new(batch).load!
      rescue Ingestion::Cancelled
        cancel_batch!(batch, stage: STAGE_EXTRACT)
        raise
      end

      # Stage 2: publish the validated staging batch into the analytics layer
      # and record the outcome. BatchPublisher refuses anything but a fully
      # accounted running batch, so a partial batch never reaches analytics.
      # Other errors propagate to the job for the I-09 retry policy.
      def publish!(batch)
        IngestionReliable.assert_not_cancelled!(batch)
        BatchPublisher.new(batch).publish!
        batch.transition_to!(:succeeded)
        # H-02 — §21.2: rows processed per ingestion, per source.
        Observability::Metrics.record(
          "ingestion.rows_written", value: batch.records_written.to_i,
          labels: { organization_id: batch.organization_id, data_source_id: batch.data_source_id,
                    data_table_id: batch.data_table_id }
        )
        record_sync_state!(batch)
        invalidate_query_cache!(batch)
        finalize_sync!(batch)
        cleanup_source_file!(batch)
      rescue Ingestion::Cancelled
        cancel_batch!(batch, stage: STAGE_PUBLISH)
        raise
      end

      # Marks a batch failed (or cancelled when it never started), records a
      # sanitized error, cleans up the staging table (cleanup contract) and
      # folds the outcome into the parent SyncJob. A batch that is already
      # terminal keeps its state.
      def fail_batch!(batch, error, stage:)
        message = safe_error_message(batch.data_source, error)
        batch.transition_to!(:failed) if batch.status == "running"
        batch.transition_to!(:cancelled) if batch.status == "pending"
      rescue SyncLifecycle::InvalidTransitionError
        nil
      else
        batch.update!(error_details: { "stage" => stage, "error" => message })
        # H-02 — §21.2: ingestion failure events (the failure rate is their
        # ratio against the rows_written/terminal outcomes per source).
        Observability::Metrics.record(
          "ingestion.batch_failed", value: 1,
          labels: { organization_id: batch.organization_id, data_source_id: batch.data_source_id,
                    stage: stage }
        )
        BatchPublisher.new(batch).discard_staging!
        finalize_sync!(batch)
        cleanup_source_file!(batch)
      end

      # I-09 AC 2 — records a cancelled batch: the load stopped between
      # batches or at a stage boundary, so nothing partial is published. The
      # staging table is discarded (cleanup contract), the parent sync is
      # finalized, and a batch the user or sync already cancelled is cleaned
      # up too. A batch that reached a different terminal state first
      # (published or failed) keeps that state and is left untouched.
      def cancel_batch!(batch, stage:)
        batch.transition_to!(:cancelled) if batch.status.in?(%w[pending running])
        return unless batch.status == "cancelled"

        batch.update!(error_details: { "stage" => stage, "error" => "ingestion cancelled" })
        BatchPublisher.new(batch).discard_staging!
        finalize_sync!(batch)
        cleanup_source_file!(batch)
      rescue SyncLifecycle::InvalidTransitionError
        nil
      end

      # Folds a terminal batch into its parent SyncJob: once no batch of the
      # sync is active, the aggregated counters are persisted and the sync
      # reaches a terminal state (succeeded only when every batch succeeded).
      # The sync is re-read from the database: its cached association can be
      # stale (e.g. a cancellation that happened while the load was running
      # must never be overwritten by a failed/succeeded transition).
      def finalize_sync!(batch)
        sync_job = batch.sync_job.reload
        batches = IngestionBatch.where(sync_job_id: sync_job.id).to_a
        return if batches.any? { |candidate| candidate.status.in?(%w[pending running]) }

        sync_job.update!(
          records_read: batches.sum(&:records_read),
          records_written: batches.sum(&:records_written),
          records_rejected: batches.sum(&:records_rejected)
        )
        all_succeeded = batches.all? { |candidate| candidate.status == "succeeded" }
        if all_succeeded
          sync_job.transition_to!(:succeeded)
        else
          sync_job.transition_to!(:failed)
          # I-09 AC 4 — every terminal failure is visible in the sync history
          # with a safe error summary: the most recent failed batch's
          # sanitized message (SyncJob sanitizes again before persistence).
          if sync_job.error_summary.blank?
            sync_job.update!(error_summary: terminal_error_summary(batches))
          end
        end
        emit_sync_metrics(sync_job)
      rescue SyncLifecycle::InvalidTransitionError
        nil
      end

      # Q-05 — the declared invalidation hook, now wired: a published batch
      # replaced the analytics content of its source table, so every dataset
      # of the organization whose definition references that table (both
      # materialized and view strategies) drops its cached query results.
      def invalidate_query_cache!(batch)
        QueryEngine::CacheManager.invalidate_data_table!(batch.data_table)
      end

      private

      # H-02 — §21.2: sync duration per source, emitted once per terminal
      # fold (the transition above raised nothing, so the sync really
      # reached its terminal state here).
      def emit_sync_metrics(sync_job)
        duration_ms = if sync_job.started_at && sync_job.completed_at
                        ((sync_job.completed_at - sync_job.started_at) * 1_000).round(2)
        end
        Observability::Metrics.record(
          "ingestion.sync_duration_ms", value: duration_ms || 0.0,
          labels: { organization_id: sync_job.organization_id,
                    data_source_id: sync_job.data_source_id, status: sync_job.status }
        )
      end

      # Post-publish state updates (plan §9.1 step 11): the source's
      # last_synced_at and the DataTable's updated_at (the analytics table
      # content itself is the materialized state, swapped atomically by the
      # publisher). DataTable carries no own last_synced_at column; per-table
      # sync times are queryable through the IngestionBatch history.
      def record_sync_state!(batch)
        batch.data_source.update!(last_synced_at: Time.current)
        batch.data_table.touch
      end

      def safe_error_message(source, error)
        secrets = source.credentials.is_a?(Hash) ? source.credentials.values.map(&:to_s) : []
        Connectors::ConnectionGuard
          .sanitize(error.message.to_s, secrets: secrets)
          .first(500)
      end

      # I-09 AC 4 — the safe summary of a failed sync: the most recent
      # failed batch's sanitized error message.
      def terminal_error_summary(batches)
        batches.reverse.find { |candidate| candidate.status == "failed" }
               &.error_details&.dig("error") || "one or more batches failed"
      end

      # I-06/I-07 — the uploaded file of a csv or xlsx source is temporary:
      # once the batch reaches a terminal state (succeeded or failed) the
      # file is deleted, so no stale upload lingers and a later sync without
      # a fresh upload fails safely instead of re-reading old content.
      # Non-file sources are unaffected.
      def cleanup_source_file!(batch)
        return unless batch.data_source.adapter_type.in?(%w[csv xlsx])

        token = batch.data_source.configuration["file_token"]
        CsvUploadStore.delete(token) if token.present?
      end
    end
  end
end
