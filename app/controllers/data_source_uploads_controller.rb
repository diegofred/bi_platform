# I-06 — CSV upload endpoint for csv-adapter data sources (plan §15 route
# conventions: authorization per endpoint, strong params, safe errors).
#
# The request only validates and stores the file, updates the source's
# configuration with the opaque storage token and enqueues
# CsvUploadIngestionJob — no parsing or ingestion happens in-request. Every
# rejection happens before the file is stored and returns a safe error
# message (no paths, no secrets).
class DataSourceUploadsController < ApplicationController
  before_action :set_data_source

  after_action :verify_authorized

  # Accepted real content types for a CSV upload. The type is sniffed from
  # the bytes (Marcel, no extension hint), so an executable renamed .csv is
  # rejected even though its name looks right.
  ACCEPTED_MIME_TYPES = %w[text/plain text/csv application/vnd.ms-excel].freeze

  def create
    authorize @data_source, :upload?

    file = params[:file]
    return redirect_to(data_source_path(@data_source), alert: rejection_message) unless valid_upload?(file)

    file.rewind
    token = CsvUploadStore.store(file)
    @data_source.update!(configuration: upload_configuration(@data_source.configuration, file, token))
    CsvUploadIngestionJob.perform_later(Current.organization.id, @data_source.id, Current.user.id)
    redirect_to data_source_path(@data_source),
                notice: "CSV file \"#{file.original_filename}\" uploaded; ingestion started."
  end

  private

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
      return false if @data_source.csv?

      @rejection_message = "Only CSV data sources accept file uploads."
      true
    end

    def rejection_message
      @rejection_message || "Choose a CSV file to upload."
    end

    def missing_file?(file)
      return false if file.is_a?(ActionDispatch::Http::UploadedFile)

      @rejection_message = "Choose a CSV file to upload."
      true
    end

    def wrong_extension?(file)
      return false if File.extname(file.original_filename.to_s).downcase == ".csv"

      @rejection_message = "The file must have a .csv extension."
      true
    end

    def wrong_content_type?(file)
      file.rewind
      type = Marcel::MimeType.for(file, name: nil)
      return false if ACCEPTED_MIME_TYPES.include?(type)
      # Marcel sniffs generic text (a plain CSV has no magic bytes) as
      # application/octet-stream; accept that type only when the bytes are
      # really text — an executable renamed .csv carries binary magic (NUL
      # bytes, ELF/PE headers) and is rejected.
      return false if type == "application/octet-stream" && textual?(file)

      @rejection_message = "The file content is not CSV (detected type: #{type})."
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
    # as the limit is exceeded, so an oversized file costs bounded work.
    def over_row_limit?(file)
      rows = 0
      CSV.foreach(file.tempfile.path) do
        rows += 1
        if rows > CsvUploadStore::MAX_ROWS
          @rejection_message = "The file exceeds the #{CsvUploadStore::MAX_ROWS} row limit."
          return true
        end
      end
      false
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
        "table_name" => Connectors::Csv.derive_table_name(file.original_filename)
      )
    end
end
