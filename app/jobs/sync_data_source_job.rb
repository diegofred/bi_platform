# I-04 — Source-level sync entry point (plan §9.1 steps 6–7): re-validates
# tenant access server-side (D-05 pattern), creates and starts the SyncJob
# (the I-02 DB lock rejects a second active sync for the same source), then
# creates one IngestionBatch per selected full-refresh table and enqueues
# IngestDataTableJob for each. All batches are created before any job is
# enqueued, so a batch finishing early can never finalize the sync while a
# sibling batch is still missing. Incremental tables are skipped here —
# cursor-based sync is I-05's pipeline.
class SyncDataSourceJob < ApplicationJob
  include DataSourceContext

  queue_as :default

  def perform(organization_id, data_source_id, user_id, data_table_ids = [])
    _, source = authorized_source(organization_id, data_source_id, user_id)
    return if source.nil?

    sync_job = SyncJob.create!(data_source: source)
    sync_job.start!
    full_refresh, skipped = select_tables(source, Array(data_table_ids))
    batches = create_batches!(sync_job, source, full_refresh)
    record_metadata!(sync_job, full_refresh, skipped, batches)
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
    # ingestion (D-06) and configured for full refresh are synced.
    def select_tables(source, ids)
      scope = source.data_tables
      scope = ids.present? ? scope.where(id: ids) : scope.where(selected_for_ingestion: true)
      tables = scope.order(:id).to_a
      tables.partition { |table| table.full_refresh? }
    end

    def create_batches!(sync_job, source, tables)
      tables.filter_map do |table|
        begin
          IngestionBatch.create!(data_source: source, data_table: table, sync_job: sync_job)
        rescue ActiveRecord::RecordNotUnique
          # Another ingestion is active for this table (I-02 DB lock).
          nil
        end
      end
    end

    def record_metadata!(sync_job, full_refresh, skipped, batches)
      sync_job.update!(
        metadata: {
          "strategy" => "full_refresh",
          "tables_selected" => full_refresh.map(&:id),
          "tables_skipped" => skipped.map { |table| { "id" => table.id, "table" => table.table_name } },
          "tables_locked" => (full_refresh.map(&:id) - batches.map(&:data_table_id))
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
