require "roo"

module Connectors
  # I-07 — XLSX file connector (plan §8.3.5), implementing the six-operation
  # contract of §8.1/§8.2 against an uploaded XLSX workbook.
  #
  # The file is addressed by the opaque token the upload flow stored in the
  # DataSource configuration (the same store I-06 uses); the token is
  # resolved through CsvUploadStore, so no caller-supplied path can ever
  # reach the filesystem. The session is read-only by construction — the
  # connector only parses the workbook — and nothing is ever executed:
  # formula cells are read as their cached values (roo never evaluates
  # formulas) and macros are ignored (roo does not run VBA).
  #
  # Sheet selection comes from the configuration ("sheet_name"; the first
  # sheet when absent). The first row of the selected sheet is the header;
  # cell values keep their workbook types (numbers, dates, booleans), so the
  # typed staging layer (I-03) consumes XLSX without string re-parsing.
  # Extraction yields bounded batches; memory is bounded by the workbook,
  # which the upload size cap already bounds.
  class Xlsx < Base
    ConnectionError = Class.new(StandardError)
    QueryError = Class.new(StandardError)

    DEFAULT_BATCH_SIZE = 500
    DEFAULT_SAMPLE_SIZE = 100
    # Hard cap on extracted rows (defense in depth on top of the upload-time
    # row limit; same order as ConnectionGuard::DEFAULT_MAX_ROWS).
    MAX_ROWS = 1_000_000
    FILE_UNAVAILABLE_MESSAGE = "the uploaded XLSX file is not available (upload the file again)"
    IDENTIFIER_RE = /\A[A-Za-z_][A-Za-z0-9_$]*\z/

    class << self
      # Derives the storage table name from the uploaded file's original name,
      # so discovery identity (data_source, table_name) is stable for the same
      # file name and independent of the temp token.
      def derive_table_name(filename)
        stem = File.basename(filename.to_s, ".*")
        return "uploaded_xlsx" if stem.empty? || (stem == filename.to_s && stem.start_with?("."))

        base = stem.downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")
        base = "uploaded_xlsx" if base.empty? || base.match?(/\A\d/)
        base.first(63)
      end
    end

    def initialize(configuration = {}, credentials = {})
      @configuration = (configuration || {}).transform_keys(&:to_s)
    end

    def test_connection
      workbook
      true
    rescue Roo::Error, Zip::Error, ArgumentError
      raise ConnectionError, FILE_UNAVAILABLE_MESSAGE
    end

    def list_tables
      [ table_name ]
    end

    def describe_table(table_name)
      return { name: table_name.to_s, columns: [] } unless table_name.to_s == self.table_name

      { name: self.table_name, columns: infer_columns }
    end

    def discover_schema
      [ describe_table(table_name) ]
    end

    # Full extract only: a workbook snapshot has no cursor semantics, so a
    # cursor is rejected loudly instead of silently re-reading everything
    # (an incremental XLSX table fails its batch with a safe error).
    def extract(table:, cursor: nil, limit: nil, batch_size: DEFAULT_BATCH_SIZE)
      raise ArgumentError, "xlsx extract does not support cursors" unless cursor.nil?
      raise QueryError, "unknown table #{table_name.inspect}" unless table.to_s == self.table_name

      return enum_for(:each_batch, limit, batch_size) unless block_given?

      each_batch(limit, batch_size) { |batch| yield batch }
    end

    def capabilities
      { incremental_sync: false, schema_discovery: true, pagination: false, read_only: true }
    end

    # The connector holds no persistent handle (each pass opens the workbook
    # fresh), so close is a no-op kept for contract parity with the database
    # connectors (the Importer always calls it).
    def close
      nil
    end

    private

    attr_reader :configuration

    def file_path
      token = configuration["file_token"]
      return if token.blank?

      CsvUploadStore.path_for(token)
    rescue ArgumentError
      nil
    end

    def table_name
      @table_name ||= begin
        name = configuration["table_name"].to_s
        name = self.class.derive_table_name(configuration["original_filename"]) if name.empty?
        name.match?(IDENTIFIER_RE) ? name : "uploaded_xlsx"
      end
    end

    # Opens the workbook and selects the configured sheet. An unknown sheet
    # name fails with a safe, actionable error; without one the first sheet
    # is used. The workbook is opened from a stream (roo's file path would
    # be extension-checked, and the store's token name carries .csv).
    def workbook
      path = file_path
      raise ConnectionError, FILE_UNAVAILABLE_MESSAGE unless path&.exist?

      book = Roo::Excelx.new(path.open("rb"))
      wanted = configuration["sheet_name"].presence
      return book if wanted.nil?

      raise QueryError, "sheet #{wanted.inspect} does not exist in the workbook (sheets: #{book.sheets.join(", ")})" unless book.sheets.include?(wanted)

      book.default_sheet = wanted
      book
    rescue Roo::Error, Zip::Error
      raise ConnectionError, FILE_UNAVAILABLE_MESSAGE
    end

    # Streams the data rows in bounded batches. The first row is the header;
    # cell values keep their workbook types (nil for empty cells) and the
    # typed staging layer binds them directly. The row cap aborts an
    # oversized workbook before the batch can grow unbounded.
    def each_batch(limit, batch_size)
      book = workbook
      header = normalize_header(header_row(book))
      fetched = 0
      batch = []
      each_data_row(book) do |cells|
        raise QueryError, "malformed sheet row: more cells than the header" if cells.length > header.length

        batch << build_row(header, cells)
        fetched += 1
        raise QueryError, "row cap exceeded: more than #{MAX_ROWS} rows" if fetched > MAX_ROWS

        if batch.size >= batch_size
          yield batch
          batch = []
        end
        break if limit && fetched >= limit
      end
      yield batch unless batch.empty?
    end

    def header_row(book)
      first = book.first_row
      raise QueryError, "the sheet is empty" if first.nil?

      book.row(first)
    end

    def each_data_row(book, &block)
      first = book.first_row
      return if first.nil?

      rows = ((first + 1)..book.last_row).each
      return rows.map { |row| row_cells(book, row) } unless block

      rows.each { |row| yield row_cells(book, row) }
    end

    def row_cells(book, row)
      book.row(row).map { |value| normalize_value(value) }
    end

    def build_row(header, cells)
      header.each_with_index.each_with_object({}) do |(name, index), row|
        row[name] = cells[index]
      end
    end

    # Whole-valued floats become integers (roo reports every number as
    # float), so integer columns extract as integers and stage as integers.
    def normalize_value(value)
      return value unless value.is_a?(Float)
      return value.to_i if value == value.to_i && value.abs < 2**62

      value
    end

    # Header names become valid storage identifiers: lowercased, non-word
    # runs collapsed to underscores, invalid leading characters prefixed, and
    # duplicates suffixed — so "First Name" and "first name" both map to
    # first_name and every name passes the identifier validation downstream.
    def normalize_header(fields)
      taken = {}
      fields.each_with_index.map do |field, index|
        name = field.to_s.delete_prefix("\uFEFF").strip.downcase
                     .gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")
        name = "column_#{index + 1}" if name.empty?
        name = "column_#{name}" if name.match?(/\A\d/)
        name = "#{name}_#{taken[name] += 1}" while taken[name]
        taken[name] = 0
        name
      end
    end

    # Type inference over a bounded sample (DEFAULT_SAMPLE_SIZE data rows):
    # a column is typed by the workbook cell types of its sample values;
    # anything mixed or empty degrades to text. The returned strings are
    # information_schema style so SchemaManager::TYPE_MAP maps them unchanged.
    def infer_columns
      book = workbook
      header = normalize_header(header_row(book))
      sample = each_data_row(book).first(DEFAULT_SAMPLE_SIZE)
      header.each_with_index.map do |name, index|
        values = sample.map { |cells| cells[index] }.compact
        { name: name, type: infer_type(values), nullable: true }
      end
    end

    def infer_type(values)
      return "text" if values.empty?

      %w[integer numeric boolean date timestamp].each do |kind|
        return TYPE_NAMES.fetch(kind) if values.all? { |value| TYPE_MATCHERS.fetch(kind).call(value) }
      end
      "text"
    end

    # Match order matters: integer before numeric, date before timestamp.
    # Whole-valued floats were normalized to integers at extraction time.
    TYPE_MATCHERS = {
      "integer" => ->(value) { value.is_a?(Integer) },
      "numeric" => ->(value) { value.is_a?(Numeric) },
      "boolean" => ->(value) { value == true || value == false },
      "date" => ->(value) { value.is_a?(Date) && !value.is_a?(DateTime) },
      "timestamp" => ->(value) { value.is_a?(Date) || value.is_a?(Time) }
    }.freeze

    # The inferred kind is translated to the information_schema-style type
    # the staging layer expects (SchemaManager::TYPE_MAP keys).
    TYPE_NAMES = {
      "integer" => "integer",
      "numeric" => "numeric",
      "boolean" => "boolean",
      "date" => "date",
      "timestamp" => "timestamp without time zone",
      "text" => "text"
    }.freeze
  end
end
