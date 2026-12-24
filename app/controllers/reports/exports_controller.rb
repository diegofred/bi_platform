# R-08 — CSV export of a report (plan §15 route POST /reports/:id/export,
# §20.4 injection protection). The controller holds no query or CSV logic:
# it authorizes, re-validates the stored definition through Q-01, executes
# through the Q-04 engine path (which re-checks dataset authorization and
# records the execution with report_id), and either streams the sanitized
# CSV inline or hands a large export to ExportReportJob.
#
# Authorization: the export executes the report's query, so it carries the
# same gate as the run endpoint (`run?`, Analyst+ per plan §6.2) — the
# Q-04 executor re-checks dataset authorization on every run regardless.
#
# Large exports (AC 3): a result truncated at the inline cap is not
# generated in the web request. The first POST enqueues ExportReportJob and
# flashes a notice; the job writes the capped CSV to a server-side temp
# file; the next POST of the same user for the same report streams that
# ready file and deletes it (the item's "temp file (cleaned)" contract).
# The file path is derived server-side from report and user ids only —
# nothing client-sent ever selects the file.
class Reports::ExportsController < ApplicationController
  after_action :verify_authorized

  # The inline cap bounds what a web request generates (AC 3). Results up
  # to it stream immediately; anything larger goes through the job, whose
  # own cap (ExportReportJob::MAX_ROWS) is the export's hard size limit.
  MAX_INLINE_ROWS = Integer(ENV.fetch("EXPORT_INLINE_MAX_ROWS", 5_000))

  def create
    authorize report, :run?

    validation = QueryEngine::Validator.validate(report.query_definition, organization: Current.organization)
    return redirect_with_invalid_definition(validation) unless validation.valid?

    result = QueryEngine::Executor.execute_definition(
      validation.definition, organization: Current.organization, user: Current.user,
      authorizer: QueryEngine::PolicyAuthorizer.new(Current.user), report: report,
      max_rows: MAX_INLINE_ROWS
    )
    return deliver_large_export(result) if result.truncated

    send_data Reports::CsvExport.call(result),
              filename: csv_filename, type: "text/csv", disposition: "attachment"
    record_export_audit(result.row_count, "inline")
  rescue QueryEngine::ExecutionError => e
    redirect_to report_path(report), alert: e.message
  end

  private

    def report
      # Tenant-scoped lookup (T-02): a report of another organization is 404.
      @report ||= Current.organization.reports.find(params[:id])
    end

    def deliver_large_export(result)
      path = ExportReportJob.export_path(report.id, Current.user.id)
      return stream_ready_export(path) if path.exist?

      ExportReportJob.perform_later(Current.organization.id, report.id, Current.user.id)
      redirect_to report_path(report),
                  notice: "This report has more than #{MAX_INLINE_ROWS} rows. " \
                          "The CSV export (capped at #{ExportReportJob::MAX_ROWS} rows) is being " \
                          "generated — use Export CSV again in a moment to download it."
    end

    def stream_ready_export(path)
      send_data path.read, filename: csv_filename, type: "text/csv", disposition: "attachment"
      File.delete(path)
      record_export_audit(nil, "background")
    end

    def redirect_with_invalid_definition(validation)
      redirect_to report_path(report),
                  alert: "The stored query definition is no longer valid: " \
                         + validation.errors.map(&:message).join("; ")
    end

    def csv_filename
      "#{report.name.parameterize.presence || "report"}-#{report.id}.csv"
    end

    # H-01 hook — the audit trail for exports (plan §21.1) is recorded here
    # until Audit::Recorder lands with H-01: one structured line carrying
    # ids and the row count only — never query results, SQL or credentials.
    def record_export_audit(row_count, source)
      Rails.logger.info(
        "[audit] action=report_export organization_id=#{Current.organization.id} " \
        "user_id=#{Current.user.id} report_id=#{report.id} source=#{source} " \
        "row_count=#{row_count || "unknown"}"
      )
    end
end
