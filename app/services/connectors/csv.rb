require "csv"

module Connectors
  # I-06 — CSV file connector (plan §8.3.4), implementing the six-operation
  # contract of §8.1/§8.2 against an uploaded CSV file.
  #
  # The file is addressed by the opaque token the upload flow (I-06) stored in
  # the DataSource configuration; the token is resolved through CsvUploadStore,
  # so no caller-supplied path can ever reach the filesystem (a configuration
  # edit cannot point the connector at an arbitrary file). The session is
  # read-only by construction — the connector only parses bytes — and no
  # formula evaluation happens anywhere: every cell is treated as text data.
  #
  # Discovery infers column types from a bounded sample of data rows and
  # returns information_schema-style type strings, so the typed staging layer
  # (I-03) consumes CSV exactly like the database connectors. Header names are
  # normalized to valid storage identifiers; extraction streams bounded
  # batches so memory stays flat regardless of file size.
  class Csv < Base
    ConnectionError = Class.new(StandardError)
    QueryError = Class.new(StandardError)

    DEFAULT_BATCH_SIZE = 500
    DEFAULT_SAMPLE_SIZE = 100
    # Hard cap on extracted rows (defense in depth on top of the upload-time
    # row limit; same order as ConnectionGuard::DEFAULT_MAX_ROWS).
    MAX_ROWS = 1_000_000
    FILE_UNAVAILABLE_MESSAGE = "the uploaded CSV file is not available (upload the file again)"
    IDENTIFIER_RE = /\A[A-Za-z_][A-Za-z0-9_$]*\z/

    class << self
      # Derives the storage table name from the uploaded file's original name,
      # so discovery identity (data_source, table_name) is stable for the same
      # file name and independent of the temp token.
      def derive_table_name(filename)
        stem = File.basename(filename.to_s, ".*")
        return "uploaded_csv" if stem.empty? || (stem == filename.to_s && stem.start_with?("."))

        base = stem.downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")
        base = "uploaded_csv" if base.empty? || base.match?(/\A\d/)
        base.first(63)
      end
    end

    def initialize(configuration = {}, credentials = {})
      @configuration = (configuration || {}).transform_keys(&:to_s)
    end

    def test_connection
      raise ConnectionError, FILE_UNAVAILABLE_MESSAGE unless file_path&.exist?

      true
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

    # Full extract only: a CSV file has no cursor semantics, so a cursor is
    # rejected loudly instead of silently re-reading everything (an
    # incremental CSV table fails its batch with a safe error).
    def extract(table:, cursor: nil, limit: nil, batch_size: DEFAULT_BATCH_SIZE)
      raise ArgumentError, "csv extract does not support cursors" unless cursor.nil?
      raise QueryError, "unknown table #{table_name.inspect}" unless table.to_s == self.table_name

      return enum_for(:each_batch, limit, batch_size) unless block_given?

      each_batch(limit, batch_size) { |batch| yield batch }
    end

    def capabilities
      { incremental_sync: false, schema_discovery: true, pagination: false, read_only: true }
    end

    # The connector holds no persistent handle (each pass opens and closes the
    # file), so close is a no-op kept for contract parity with the database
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
        name.match?(IDENTIFIER_RE) ? name : "uploaded_csv"
      end
    end

    # Streams the data rows in bounded batches. The header row is consumed as
    # column names; every cell stays a string ("" becomes nil) and the typed
    # staging layer casts it. A malformed row fails the pass with a safe
    # error; the row cap aborts an oversized file before memory can grow.
    def each_batch(limit, batch_size)
      path = file_path
      raise ConnectionError, FILE_UNAVAILABLE_MESSAGE unless path&.exist?

      fetched = 0
      batch = []
      handle = CSV.open(path, "rb")
      header = normalize_header(shift_header_row(handle))
      handle.each do |raw|
        raise QueryError, "malformed CSV row: wrong field count" if raw.length > header.length

        batch << build_row(header, raw)
        fetched += 1
        raise QueryError, "row cap exceeded: more than #{MAX_ROWS} rows" if fetched > MAX_ROWS

        if batch.size >= batch_size
          yield batch
          batch = []
        end
        break if limit && fetched >= limit
      end
      yield batch unless batch.empty?
    rescue CSV::MalformedCSVError
      raise QueryError, "malformed CSV file: could not be parsed"
    ensure
      handle&.close
    end

    def shift_header_row(handle)
      raw = handle.shift
      raise QueryError, "the CSV file is empty" if raw.nil?

      raw
    end

    def build_row(header, fields)
      header.each_with_index.each_with_object({}) do |(name, index), row|
        value = fields[index]
        row[name] = value.nil? || value == "" ? nil : value
      end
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
    # a column is typed by its most specific common format; anything mixed or
    # empty degrades to text. The returned strings are information_schema
    # style so SchemaManager::TYPE_MAP maps them unchanged.
    def infer_columns
      sample = read_sample
      header = normalize_header(shift_header_row(CSV.open(file_path, "rb")))
      header.each_with_index.map do |name, index|
        values = sample.filter_map { |row| row[index] }.reject(&:empty?)
        { name: name, type: infer_type(values), nullable: true }
      end
    end

    def read_sample
      path = file_path
      raise ConnectionError, FILE_UNAVAILABLE_MESSAGE unless path&.exist?

      handle = CSV.open(path, "rb")
      handle.shift
      handle.each.first(DEFAULT_SAMPLE_SIZE)
    rescue CSV::MalformedCSVError
      raise QueryError, "malformed CSV file: could not be parsed"
    ensure
      handle&.close
    end

    def infer_type(values)
      return "text" if values.empty?

      %w[integer numeric boolean date timestamp].each do |kind|
        return TYPE_NAMES.fetch(kind) if values.all? { |value| value.match?(TYPE_PATTERNS[kind]) }
      end
      "text"
    end

    # Match order matters: integer before numeric, date before timestamp.
    TYPE_PATTERNS = {
      "integer" => /\A[+-]?\d+\z/,
      "numeric" => /\A[+-]?\d*\.?\d+([eE][+-]?\d+)?\z/,
      "boolean" => /\A(true|false|t|f|yes|no|1|0)\z/i,
      "date" => /\A\d{4}-\d{2}-\d{2}\z/,
      "timestamp" => /\A\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?\z/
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
