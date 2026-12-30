# I-10 — Sync operations UI (plan §7.2 operator surface): trigger a sync for
# a source (optionally scoped to explicit table ids) and list its sync jobs
# with status, counters, duration and safe batch error details. Nested under
# the data source so every lookup is tenant-scoped through Current.organization
# (plan §6.3). Triggering is source management (DataSourcePolicy#sync?, the
# same matrix SyncDataSourceJob re-validates server-side); history is
# data-modeling visibility (Analyst+); Viewers are denied both.
class SyncJobsController < ApplicationController
  before_action :set_data_source

  after_action :verify_authorized

  # Read-mostly monitoring list, newest first. The cap bounds the page; the
  # full history stays in the database (§15.2: bounded list endpoints).
  RECENT_LIMIT = 50

  helper_method :sync_duration, :safe_batch_errors, :safe_error_summary

  def index
    authorize @data_source, :sync_history?

    @sync_jobs = SyncJob.where(data_source: @data_source)
                        .order(created_at: :desc, id: :desc).limit(RECENT_LIMIT)
    @batches_by_job = IngestionBatch.where(sync_job_id: @sync_jobs).order(:id)
                                    .group_by(&:sync_job_id)
  end

  def create
    authorize @data_source, :sync?

    # Data-source-operations: a trigger with nothing to sync is refused with
    # actionable feedback — no doomed job is enqueued and no success toast
    # claims a sync started. Explicit ids are scoped to this source's
    # selected tables server-side; without ids the selection decides.
    tables = effective_sync_tables
    if tables.empty?
      redirect_to data_source_data_tables_path(@data_source),
                  alert: "No tables are selected for ingestion — select tables from the source's tables page."
      return
    end

    SyncDataSourceJob.perform_later(
      Current.organization.id, @data_source.id, Current.user.id, tables.map(&:id)
    )
    redirect_to data_source_sync_jobs_path(@data_source),
                notice: "Sync started for \"#{@data_source.name}\"."
  end

  private

    # Tenant-scoped lookup: a source of another organization is 404.
    def set_data_source
      @data_source = Current.organization.data_sources.find(params[:data_source_id])
    end

    # Wall-clock duration of a terminal run; "—" while pending/running.
    def sync_duration(record)
      return "—" if record.started_at.nil? || record.completed_at.nil?

      format("%.1fs", record.completed_at - record.started_at)
    end

    # Batch error details are sanitized at persistence (IngestionBatch), but
    # rendering joins them through one more redaction pass so nothing that
    # ever contained a secret reaches the page (D-07 defense in depth).
    def safe_batch_errors(batch)
      details = batch.error_details.map { |key, value| "#{key}: #{value}" }.join("; ")
      sanitize_with_source_secrets(details)
    end

    # Same defense in depth for the job-level error summary.
    def safe_error_summary(job)
      sanitize_with_source_secrets(job.error_summary.to_s)
    end

    def sanitize_with_source_secrets(text)
      Connectors::ConnectionGuard.sanitize(
        text, secrets: (@data_source.credentials || {}).values.map(&:to_s)
      )
    end

    # Explicit table ids are scoped to this source server-side — a foreign or
    # unknown id is dropped, never forwarded to the job (plan §6.3). Without
    # ids the job syncs the tables selected for ingestion (I-04 default).
    # Either way only selected tables qualify; the empty case is refused by
    # the caller before any job is enqueued.
    def effective_sync_tables
      scope = @data_source.data_tables.where(selected_for_ingestion: true)
      return scope if params[:data_table_ids].blank?

      scope.where(id: Array(params[:data_table_ids]))
    end
end
