# I-04 — Source-level sync entry point (plan §9.1 steps 6–7): re-validates
# tenant access server-side (D-05 pattern), creates and starts the SyncJob
# (the I-02 DB lock rejects a second active sync for the same source), then
# creates one IngestionBatch per selected table and enqueues
# IngestDataTableJob for each. All batches are created before any job is
# enqueued, so a batch finishing early can never finalize the sync while a
# sibling batch is still missing.
#
# I-05 — incremental tables are no longer skipped: each one starts a batch
# at the checkpoint of its last succeeded batch (source_cursor), which the
# pipeline advances only on successful publication. An incremental table
# without primary-key metadata cannot be deduplicated across runs (the
# merge publication upserts by primary key) and is skipped with a recorded
# reason until it is configured.
class SyncDataSourceJob < ApplicationJob
  include DataSourceContext

  queue_as :default

  def perform(organization_id, data_source_id, user_id, data_table_ids = [])
    _, source = authorized_source(organization_id, data_source_id, user_id)
    return if source.nil?

    sync_job = SyncJob.create!(data_source: source)
    sync_job.start!
    full_refresh, incremental, skipped = select_tables(source, Array(data_table_ids))
    batches = create_batches!(sync_job, source, full_refresh, incremental)
    record_metadata!(sync_job, full_refresh, incremental, skipped, batches)
    batches.each { |batch| IngestDataTableJob.perform_later(batch.id) }
    sync_job.transition_to!(:cancelled) if batches.empty?
    sync_job
  rescue ActiveRecord::RecordNotUnique
    # The I-02 partial unique index rejected a second active sync for this
    # source; the running one stays authoritative (I-09 formalizes retries).
    Rails.logger.info("[SyncDataSourceJob] source=#{data_source_id} sync already active")
    nil
  rescue StandardError => e
    fail_sync_job!(sync_job, e) if sync_job
    Rails.logger.error("[SyncDataSourceJob] source=#{data_source_id} failed: #{e.class}")
    nil
  end

  private

    # Explicit table ids win; without them the tables the user selected for
    # ingestion (D-06) are synced, in both strategies.
    def select_tables(source, ids)
      scope = source.data_tables
      scope = ids.present? ? scope.where(id: ids) : scope.where(selected_for_ingestion: true)
      tables = scope.order(:id).to_a
      full_refresh, incremental = tables.partition { |table| table.full_refresh? }
      publishable, unpublishable = incremental.partition { |table| table.primary_key_metadata.present? }
      skipped = unpublishable.map do |table|
        { "id" => table.id, "table" => table.table_name,
          "reason" => "incremental sync requires primary key metadata" }
      end
      [ full_refresh, publishable, skipped ]
    end

    def create_batches!(sync_job, source, full_refresh, incremental)
      batches = full_refresh.map { |table| [ table, {} ] }
      batches += incremental.map { |table| [ table, start_cursor(table) ] }
      batches.filter_map do |table, cursor|
        begin
          IngestionBatch.create!(
            data_source: source, data_table: table, sync_job: sync_job, source_cursor: cursor
          )
        rescue ActiveRecord::RecordNotUnique
          # Another ingestion is active for this table (I-02 DB lock).
          nil
        end
      end
    end

    # The starting checkpoint of an incremental batch: the cursor value the
    # last succeeded batch reached. A checkpoint recorded for a different
    # cursor column (reconfigured table) is ignored, and so is an empty one
    # (the last succeeded batch was a full refresh) — both start from the
    # full table, which the merge publication deduplicates safely.
    def start_cursor(table)
      checkpoint = IngestionBatch.where(data_table_id: table.id, status: "succeeded")
                                 .order(:id).last&.source_cursor.presence
      return {} if checkpoint.blank? || checkpoint["column"] != table.cursor_column

      { "column" => table.cursor_column, "value" => checkpoint["value"] }
    end

    def record_metadata!(sync_job, full_refresh, incremental, skipped, batches)
      selected = full_refresh + incremental
      strategy = if incremental.empty?
                   "full_refresh"
      elsif full_refresh.empty?
                   "incremental"
      else
                   "mixed"
      end
      sync_job.update!(
        metadata: {
          "strategy" => strategy,
          "tables_selected" => selected.map(&:id),
          "tables_skipped" => skipped,
          "tables_locked" => (selected.map(&:id) - batches.map(&:data_table_id))
        }
      )
    end

    def fail_sync_job!(sync_job, error)
      sync_job.transition_to!(:failed) if sync_job.running?
    rescue SyncLifecycle::InvalidTransitionError
      nil
    ensure
      # error_summary is sanitized against the source's credentials by the
      # SyncJob model before persistence (I-02 AC 4).
      sync_job.update!(error_summary: error.message.first(500)) if sync_job.reload.failed?
    end
end
