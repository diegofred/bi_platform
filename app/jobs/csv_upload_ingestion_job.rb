# I-06/I-07 — Background ingestion of an uploaded file (CSV or XLSX; plan
# §9.3: file processing never happens in-request). Tenant access is
# re-validated server-side (T-02 rule), the uploaded file is discovered
# (which creates or refreshes the DataTable with the inferred column types),
# the table is selected for ingestion, and the standard I-04 sync pipeline
# takes over — so file ingestion is exactly the same batch machinery as
# database sources.
class CsvUploadIngestionJob < ApplicationJob
  include DataSourceContext

  queue_as :default

  def perform(organization_id, data_source_id, user_id)
    _, source = authorized_source(organization_id, data_source_id, user_id)
    return if source.nil?

    DiscoverDataSourceSchemaJob.perform_now(organization_id, source.id, user_id)
    table = source.data_tables.find_by(table_name: source.configuration["table_name"])
    raise TableNotDiscoveredError, "the uploaded file could not be read as #{source.adapter_type.upcase}" if table.nil?

    table.update!(selected_for_ingestion: true)
    SyncDataSourceJob.perform_now(organization_id, source.id, user_id)
  rescue StandardError => e
    record_discovery_failure(source, e) if source
  end

  class TableNotDiscoveredError < StandardError; end
end
