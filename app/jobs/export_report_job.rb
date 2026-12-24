# R-08 — background CSV export for large reports (AC 3: "large exports run
# in a job with size caps"). The organization and user are re-resolved
# server-side from the explicit ids (T-02 rule), the stored definition is
# re-validated (the dataset may have changed since the export was queued)
# and the Q-04 executor re-checks dataset authorization for the requesting
# user before anything is generated.
#
# Size caps (plan §11.4): MAX_ROWS bounds the export regardless of the
# table size, and a longer statement timeout keeps a big export from being
# killed by the interactive 5s limit while still bounded. The CSV is
# written atomically (partial file renamed into place) to a server-side
# temp path keyed by report and user ids; a failed generation never leaves
# a partial file behind, and the requesting POST streams and deletes the
# file once it is ready.
class ExportReportJob < ApplicationJob
  queue_as :default

  # The export's hard row cap (env-configurable). Anything beyond it is not
  # part of the export — the row limit is honored, not exceeded silently.
  MAX_ROWS = Integer(ENV.fetch("EXPORT_MAX_ROWS", 100_000))
  # Large exports read more data than an interactive run; the timeout stays
  # bounded but generous (env-configurable).
  STATEMENT_TIMEOUT_MS = Integer(ENV.fetch("EXPORT_STATEMENT_TIMEOUT_MS", 30_000))
  EXPORTS_DIR = Rails.root.join("tmp/exports")

  class << self
    # Server-side temp path for one user's export of one report. Derived
    # from ids only — never from client-sent input — and overwritten on
    # regeneration, so a stale file can never accumulate.
    def export_path(report_id, user_id)
      EXPORTS_DIR.join("report-#{report_id}-user-#{user_id}.csv")
    end
  end

  def perform(organization_id, report_id, user_id)
    organization = TenantContext.resolve_organization!(organization_id)
    Current.organization = organization
    report = organization.reports.find_by(id: report_id)
    user = User.find_by(id: user_id)
    return if report.nil? || user.nil?

    validation = QueryEngine::Validator.validate(report.query_definition, organization: organization)
    unless validation.valid?
      Rails.logger.warn("[ExportReportJob] report=#{report_id} skipped: the stored definition is invalid")
      return
    end

    result = QueryEngine::Executor.execute_definition(
      validation.definition, organization: organization, user: user,
      authorizer: QueryEngine::PolicyAuthorizer.new(user),
      statement_timeout_ms: STATEMENT_TIMEOUT_MS, max_rows: MAX_ROWS
    )
    write_export!(report, user, result)
    record_export_audit(report, user, result.row_count)
  rescue QueryEngine::ExecutionError, ActiveRecord::RecordNotFound => e
    Rails.logger.error("[ExportReportJob] report=#{report_id} failed: #{e.message}")
  ensure
    cleanup_partial!
  end

  private

    def write_export!(report, user, result)
      path = self.class.export_path(report.id, user.id)
      path.dirname.mkpath
      @partial_path = path.dirname.join("#{path.basename}.#{$PROCESS_ID}.partial")
      @partial_path.write(Reports::CsvExport.call(result))
      File.rename(@partial_path.to_s, path.to_s)
    end

    # A failed generation must never leave a partial file (the item's
    # "temp file (cleaned)" contract); after a successful rename the
    # partial path no longer exists and this is a no-op.
    def cleanup_partial!
      @partial_path&.delete if @partial_path&.exist?
    end

    # H-01 hook — the audit event for exports (plan §21.1) is recorded here
    # until Audit::Recorder lands with H-01: ids and the row count only,
    # never query results, SQL or credentials.
    def record_export_audit(report, user, row_count)
      Rails.logger.info(
        "[audit] action=report_export organization_id=#{report.organization_id} " \
        "user_id=#{user.id} report_id=#{report.id} source=background row_count=#{row_count}"
      )
    end
end
