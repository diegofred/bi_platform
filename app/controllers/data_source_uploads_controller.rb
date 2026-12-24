# I-06/I-07 — File upload endpoint for file-adapter data sources (plan §15
# route conventions: authorization per endpoint, strong params, safe errors).
#
# The request only validates and stores the file, updates the source's
# configuration with the opaque storage token and enqueues
# CsvUploadIngestionJob — no parsing or ingestion happens in-request (the
# row-count check parses metadata only, bounded by the size cap). Every
# rejection happens before the file is stored and returns a safe error
# message (no paths, no secrets).
class DataSourceUploadsController < ApplicationController
  before_action :set_data_source

  after_action :verify_authorized

  # H-03 — HTTP-level payload bound for upload requests (AC 3): a request
  # body over the cap is rejected with 413 before any parsing or storage.
  # The cap is env-configurable and must stay above the per-file limit
  # (CsvUploadStore::MAX_FILE_BYTES) so a legitimate file at the cap passes
  # (multipart framing adds only a small overhead).
  UPLOAD_BODY_LIMIT_BYTES = Integer(ENV.fetch("UPLOAD_BODY_LIMIT_BYTES", 12 * 1024 * 1024))

  # Accepted real content types per file adapter. The type is sniffed from
  # the bytes (Marcel, no extension hint), so an executable renamed .csv or
  # .xlsx is rejected even though its name looks right.
  ACCEPTED_MIME_TYPES = {
    "csv" => %w[text/plain text/csv application/vnd.ms-excel],
    "xlsx" => %w[application/vnd.openxmlformats-officedocument.spreadsheetml.sheet]
  }.freeze
  ACCEPTED_EXTENSIONS = { "csv" => ".csv", "xlsx" => ".xlsx" }.freeze
  FILE_LABELS = { "csv" => "CSV", "xlsx" => "XLSX" }.freeze

  def create
    authorize @data_source, :upload?

    return if oversized_body?

    file = params[:file]
    return redirect_to(data_source_path(@data_source), alert: rejection_message) unless valid_upload?(file)

    file.rewind
    token = CsvUploadStore.store(file)
    @data_source.update!(configuration: upload_configuration(@data_source.configuration, file, token))
    CsvUploadIngestionJob.perform_later(Current.organization.id, @data_source.id, Current.user.id)
    redirect_to data_source_path(@data_source),
                notice: "#{file_label} file \"#{file.original_filename}\" uploaded; ingestion started."
  end

  private

    # H-03 AC 3 — the 413 happens before the file is read, sniffed or
    # stored; the message names only the limit, never the path or content.
    def oversized_body?
      return false unless request.content_length.to_i > UPLOAD_BODY_LIMIT_BYTES

      message = "The upload exceeds the #{UPLOAD_BODY_LIMIT_BYTES / (1024 * 1024)} MB request limit."
      respond_to do |format|
        format.json do
          render json: { error: { code: "payload_too_large", message: message } },
                 status: :payload_too_large
        end
        format.html do
          flash.now[:alert] = message
          render "data_sources/show", status: :payload_too_large
        end
      end
      true
    end

    def set_data_source
      # Tenant-scoped lookup: a source of another organization is 404.
      @data_source = Current.organization.data_sources.find(params[:data_source_id])
    end

    def valid_upload?(file)
      return false if wrong_source_type?
      return false if missing_file?(file)
      return false if wrong_extension?(file)
      return false if wrong_content_type?(file)
      return false if oversized?(file)
      return false if over_row_limit?(file)
      return false if sync_already_active?

      true
    end

    def wrong_source_type?
      return false if file_adapter?

      @rejection_message = "Only CSV and XLSX data sources accept file uploads."
      true
    end

    def rejection_message
      @rejection_message || "Choose a #{file_label} file to upload."
    end

    def file_adapter?
      @data_source.csv? || @data_source.xlsx?
    end

    def file_label
      FILE_LABELS.fetch(@data_source.adapter_type, "CSV")
    end

    def missing_file?(file)
      return false if file.is_a?(ActionDispatch::Http::UploadedFile)

      @rejection_message = "Choose a #{file_label} file to upload."
      true
    end

    def wrong_extension?(file)
      return false if File.extname(file.original_filename.to_s).downcase == ACCEPTED_EXTENSIONS.fetch(@data_source.adapter_type, ".csv")

      @rejection_message = "The file must have a #{ACCEPTED_EXTENSIONS.fetch(@data_source.adapter_type, ".csv")} extension."
      true
    end

    def wrong_content_type?(file)
      file.rewind
      type = Marcel::MimeType.for(file, name: nil)
      return false if ACCEPTED_MIME_TYPES.fetch(@data_source.adapter_type, []).include?(type)
      # Marcel sniffs generic text (a plain CSV has no magic bytes) as
      # application/octet-stream; accept that type only when the bytes are
      # really text — an executable renamed .csv carries binary magic (NUL
      # bytes, ELF/PE headers) and is rejected.
      return false if type == "application/octet-stream" && @data_source.csv? && textual?(file)

      @rejection_message = "The file content is not #{file_label} (detected type: #{type})."
      true
    end

    def textual?(file)
      head = file.read(4096).to_s
      file.rewind
      head.force_encoding(Encoding::UTF_8).valid_encoding? && !head.include?("\0")
    end

    def oversized?(file)
      return false if file.size <= CsvUploadStore::MAX_FILE_BYTES

      @rejection_message = "The file exceeds the #{CsvUploadStore::MAX_FILE_BYTES / (1024 * 1024)} MB upload limit."
      true
    end

    # Counted by parsing rows (not lines), bounded: the check stops as soon
    # as the limit is exceeded, so an oversized file costs bounded work. For
    # XLSX the count reads the selected sheet's row metadata through roo
    # (no cell values are parsed). Returns true to reject the upload.
    def over_row_limit?(file)
      rows = @data_source.xlsx? ? xlsx_row_count(file) : csv_row_count(file)
      return true if rows == :unreadable
      return false if rows.nil? || rows <= CsvUploadStore::MAX_ROWS

      @rejection_message = "The file exceeds the #{CsvUploadStore::MAX_ROWS} row limit."
      true
    end

    def csv_row_count(file)
      rows = 0
      CSV.foreach(file.tempfile.path) do
        rows += 1
        return rows if rows > CsvUploadStore::MAX_ROWS
      end
      rows
    end

    def xlsx_row_count(file)
      file.rewind
      book = Roo::Excelx.new(File.open(file.tempfile.path, "rb"))
      sheet = @data_source.configuration["sheet_name"].presence
      book.default_sheet = sheet if sheet.present?
      return 0 if book.first_row.nil?

      book.last_row - book.first_row
    rescue Roo::Error, Zip::Error
      # A structurally invalid workbook must not be stored: reject it here
      # with a safe message (the content-type sniff cannot catch every
      # malformed zip).
      @rejection_message = "The file could not be read as an XLSX workbook."
      :unreadable
    end

    def sync_already_active?
      return false unless SyncJob.where(data_source_id: @data_source.id, status: %w[pending running]).exists?

      @rejection_message = "A sync is already running for this source; wait for it to finish before uploading."
      true
    end

    # The upload replaces the previous file: the new token, the original file
    # name (for display) and the derived table name (stable discovery
    # identity) are recorded server-side; every other configuration key is
    # preserved.
    def upload_configuration(configuration, file, token)
      (configuration || {}).merge(
        "file_token" => token,
        "original_filename" => file.original_filename.to_s,
        "table_name" => derive_table_name(file.original_filename)
      )
    end

    def derive_table_name(original_filename)
      if @data_source.xlsx?
        Connectors::Xlsx.derive_table_name(original_filename)
      else
        Connectors::Csv.derive_table_name(original_filename)
      end
    end
end
