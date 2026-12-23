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

    SyncDataSourceJob.perform_later(
      Current.organization.id, @data_source.id, Current.user.id, selected_table_ids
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
    def selected_table_ids
      return [] if params[:data_table_ids].blank?

      @data_source.data_tables.where(id: Array(params[:data_table_ids])).pluck(:id)
    end
end
