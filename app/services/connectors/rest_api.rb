require "json"
require "time"
require "uri"

module Connectors
  # I-08 — REST API connector (plan §8.3), implementing the six-operation
  # contract of §8.1/§8.2 against a generic paginated JSON API. One
  # parameterized connector, not per-API code: the base URL, collection path,
  # pagination strategy (page / cursor / next-link), auth (API key header or
  # Bearer token — the recorded MVP decision, plan §25.2 #4) and the response
  # envelope key are all configuration.
  #
  # Security posture (plan §8.4): every outbound request goes through the
  # D-07 ConnectionGuard — the target host is validated against SSRF
  # (loopback/link-local/private ranges refused unless the organization
  # allowlists them), resolved and pinned, TLS verification forced on for
  # https, timeouts bounded and response/row caps enforced. Next links are
  # followed only when they point at the configured host. Auth secrets are
  # sent as headers only, never logged, and every raised message is
  # sanitized through the guard's redaction.
  #
  # The guard's allowlist comes from the tenant context (T-02): the
  # connector reads Current.organization — the same organization the
  # calling job/request re-validated server-side — so an explicit kwarg is
  # only needed by unit specs. No allowlist means fail closed.
  class RestApi < Base
    ConnectionError = Class.new(StandardError)
    QueryError = Class.new(StandardError)

    DEFAULT_BATCH_SIZE = 500
    DEFAULT_PER_PAGE = 100
    DEFAULT_SAMPLE_SIZE = 100
    DEFAULT_MAX_RETRIES = 3
    DEFAULT_RETRY_BACKOFF_S = 1.0
    DEFAULT_MAX_ROWS = ConnectionGuard::DEFAULT_MAX_ROWS
    DEFAULT_MAX_RESPONSE_BYTES = ConnectionGuard::DEFAULT_MAX_RESPONSE_BYTES
    MAX_RETRY_AFTER_S = 60

    CONNECTION_ERROR_MESSAGE = "could not connect to the API (check the base URL and credentials)"
    RATE_LIMIT_MESSAGE = "the API rate limit (HTTP 429) did not clear after %d retries"
    # A cursor column is a JSON key, not a SQL identifier, so any non-empty
    # name is accepted; it only ever flows into checkpoints and row hashes.
    CURSOR_COLUMN_RE = /\A[^[:space:]]+\z/

    PAGINATION_STRATEGIES = %w[page cursor link].freeze
    AUTH_TYPES = %w[none api_key bearer].freeze

    def initialize(configuration = {}, credentials = {}, allowlist: nil)
      @settings = normalize_settings(configuration, credentials)
      @guard = ConnectionGuard.new(
        allowlist: allowlist.nil? ? organization_allowlist : allowlist,
        max_rows: settings[:max_rows],
        max_response_bytes: settings[:max_response_bytes]
      )
    end

    def test_connection
      checked_response(first_page_path)
      true
    rescue QueryError => e
      raise ConnectionError, e.message
    end

    def list_tables
      [ table_name ]
    end

    def describe_table(table_name)
      return { name: table_name.to_s, columns: [] } unless table_name.to_s == self.table_name

      { name: self.table_name, columns: infer_columns(sample_rows) }
    end

    def discover_schema
      [ describe_table(table_name) ]
    end

    # Full extract when `cursor` is nil; incremental extract when cursor is
    # { column:, value: } (the I-04/I-05 pipeline shape): rows at or before
    # the cursor value are filtered out client-side (the generic-API
    # equivalent of an `updated_at` keyset). Yields batches of row hashes;
    # returns an Enumerator when no block is given. `limit` caps the total.
    def extract(table:, cursor: nil, limit: nil, batch_size: DEFAULT_BATCH_SIZE)
      raise QueryError, "unknown table #{table_name.inspect} for this source" unless table.to_s == table_name

      return enum_for(:each_batch, cursor, limit, batch_size) unless block_given?

      each_batch(cursor, limit, batch_size) { |batch| yield batch }
    end

    def capabilities
      { incremental_sync: true, schema_discovery: true, pagination: true, read_only: true }
    end

    # The connector holds no persistent handle (each request opens and closes
    # its connection), so close is a no-op kept for contract parity (the
    # Importer always calls it).
    def close
      nil
    end

    private

    attr_reader :settings, :guard

    def organization_allowlist
      Current.organization&.connector_host_allowlist || []
    end

    def normalize_settings(configuration, credentials)
      merged = stringify_keys(configuration).merge(stringify_keys(credentials))
      {
        base_url: merged["base_url"].to_s.strip,
        path: merged["path"].presence || "/",
        table_name: merged["table_name"].presence,
        pagination: PAGINATION_STRATEGIES.include?(merged["pagination"]) ? merged["pagination"] : "page",
        page_param: merged["page_param"].presence || "page",
        per_page_param: merged["per_page_param"].presence || "per_page",
        per_page: integer_setting(merged["per_page"], DEFAULT_PER_PAGE),
        start_page: integer_setting(merged["start_page"], 1),
        cursor_param: merged["cursor_param"].presence || "cursor",
        cursor_key: merged["cursor_key"].presence || "next_cursor",
        link_key: merged["link_key"].presence || "next_page_url",
        data_key: merged["data_key"].presence || "data",
        max_retries: integer_setting(merged["max_retries"], DEFAULT_MAX_RETRIES),
        retry_backoff_s: float_setting(merged["retry_backoff_s"], DEFAULT_RETRY_BACKOFF_S),
        auth_type: AUTH_TYPES.include?(merged["auth_type"]) ? merged["auth_type"] : "none",
        header_name: merged["header_name"].presence || "X-API-Key",
        api_key: merged["api_key"].to_s,
        bearer_token: merged["bearer_token"].to_s,
        max_rows: integer_setting(merged["max_rows"], DEFAULT_MAX_ROWS),
        max_response_bytes: integer_setting(merged["max_response_bytes"], DEFAULT_MAX_RESPONSE_BYTES)
      }
    end

    def integer_setting(value, fallback)
      Integer(value || fallback)
    rescue ArgumentError, TypeError
      fallback
    end

    def float_setting(value, fallback)
      Float(value || fallback)
    rescue ArgumentError, TypeError
      fallback
    end

    def stringify_keys(hash)
      (hash || {}).transform_keys(&:to_s)
    end

    # --- HTTP layer -----------------------------------------------------

    def base_uri
      @base_uri ||= begin
        uri = URI.parse(settings[:base_url])
        raise URI::InvalidURIError unless uri.is_a?(URI::HTTP) && uri.host

        uri
      rescue URI::InvalidURIError
        raise ConnectionError, "configuration must include a valid http(s) base_url"
      end
    end

    def effective_port
      base_uri.port || (base_uri.scheme == "https" ? 443 : 80)
    end

    # The request goes to the guard-pinned IP, so the original Host header
    # must be set explicitly (ConnectionGuard contract).
    def pinned_ip
      @pinned_ip ||= guard.validate_target!(base_uri.host, effective_port)
    end

    def host_header
      default_port = base_uri.scheme == "https" ? 443 : 80
      base_uri.port == default_port ? base_uri.host : "#{base_uri.host}:#{base_uri.port}"
    end

    def collection_path
      path = settings[:path].start_with?("/") ? settings[:path] : "/#{settings[:path]}"
      "#{base_uri.path.delete_suffix('/')}#{path}"
    end

    def first_page_path
      query = {}
      query[settings[:per_page_param]] = settings[:per_page] unless settings[:pagination] == "link"
      query[settings[:page_param]] = settings[:start_page] if settings[:pagination] == "page"
      build_path(collection_path, query)
    end

    def build_path(path, query)
      return path if query.empty?

      "#{path}?#{URI.encode_www_form(query)}"
    end

    def perform_request(path_and_query)
      http = guard.http_connection(base_uri.host, effective_port, use_ssl: base_uri.scheme == "https")
      request = Net::HTTP::Get.new(path_and_query)
      # The request goes to the guard-pinned IP, so the original Host header
      # must be set when it differs from the target address (ConnectionGuard
      # contract); for an IP-literal base URL it is already correct.
      request["Host"] = host_header unless pinned_ip == base_uri.host.downcase
      request["Accept"] = "application/json"
      apply_auth!(request)
      http.request(request)
    rescue ConnectionGuard::BlockedHostError, ConnectionGuard::InvalidTargetError => e
      raise ConnectionError, sanitize(e.message)
    rescue SocketError, SystemCallError, IOError,
           Net::OpenTimeout, Net::ReadTimeout, OpenSSL::SSL::SSLError
      raise ConnectionError, CONNECTION_ERROR_MESSAGE
    end

    def apply_auth!(request)
      case settings[:auth_type]
      when "api_key"
        raise ConnectionError, "credentials must include an api_key for auth_type api_key" if settings[:api_key].empty?

        request[settings[:header_name]] = settings[:api_key]
      when "bearer"
        raise ConnectionError, "credentials must include a bearer_token for auth_type bearer" if settings[:bearer_token].empty?

        request["Authorization"] = "Bearer #{settings[:bearer_token]}"
      end
    end

    # 429 handling (I-08 AC 2): Retry-After is honored (bounded), otherwise
    # exponential backoff; a persistent 429 raises after max_retries so the
    # pipeline fails the batch terminally (I-09 consumes the error).
    def request_with_retries(path_and_query)
      attempts = 0
      loop do
        attempts += 1
        response = perform_request(path_and_query)
        return response unless response.code == "429"
        raise QueryError, format(RATE_LIMIT_MESSAGE, settings[:max_retries]) if attempts > settings[:max_retries]

        sleep_retry(retry_delay(response, attempts))
      end
    end

    def retry_delay(response, attempts)
      retry_after = response["Retry-After"].to_s
      return [ retry_after.to_i, MAX_RETRY_AFTER_S ].min if retry_after.match?(/\A\d+\z/)

      settings[:retry_backoff_s] * (2**(attempts - 1))
    end

    def sleep_retry(seconds)
      sleep(seconds)
    end

    def checked_response(path_and_query)
      response = request_with_retries(path_and_query)
      code = response.code.to_i
      if code.between?(200, 299)
        body = response.body.to_s
        guard.check_response_size!(body.bytesize)
        parse_json(body)
      elsif code.between?(300, 399)
        raise QueryError, "the API returned a redirect (HTTP #{code}); redirects are not followed"
      else
        raise QueryError, "the API request failed with HTTP #{code}"
      end
    rescue ConnectionGuard::CapExceededError => e
      raise QueryError, sanitize(e.message)
    end

    def parse_json(body)
      JSON.parse(body)
    rescue JSON::ParserError
      raise QueryError, "the API response is not valid JSON"
    end

    def sanitize(message)
      ConnectionGuard.sanitize(message, secrets: [ settings[:api_key], settings[:bearer_token] ])
    end

    # --- Response shape -------------------------------------------------

    # Returns [rows, body]: rows are string-keyed hashes; the raw body is
    # needed by the cursor/link strategies to read the next-page pointer.
    def fetch_rows(path_and_query)
      body = checked_response(path_and_query)
      [ rows_from(body), body ]
    end

    def rows_from(body)
      raw = body.is_a?(Array) ? body : body.is_a?(Hash) ? body[settings[:data_key]] : nil
      raise QueryError, "unexpected API response shape: expected a JSON array of objects" unless raw.is_a?(Array)

      raw.each_with_index.map do |row, index|
        unless row.is_a?(Hash)
          raise QueryError, "unexpected row shape at position #{index}: expected a JSON object"
        end

        row.transform_keys(&:to_s)
      end
    end

    # --- Pagination walk ------------------------------------------------

    def each_page
      case settings[:pagination]
      when "page" then each_page_strategy { |rows| yield rows }
      when "cursor" then each_cursor_strategy { |rows| yield rows }
      else each_link_strategy { |rows| yield rows }
      end
    end

    def each_page_strategy
      page = settings[:start_page]
      loop do
        rows, = fetch_rows(first_page_path_with_page(page))
        yield rows
        break if rows.empty? || rows.size < settings[:per_page]

        page += 1
      end
    end

    def first_page_path_with_page(page)
      build_path(collection_path, settings[:per_page_param] => settings[:per_page],
                                 settings[:page_param] => page)
    end

    def each_cursor_strategy
      cursor = nil
      loop do
        query = {}
        query[settings[:per_page_param]] = settings[:per_page]
        query[settings[:cursor_param]] = cursor if cursor
        rows, body = fetch_rows(build_path(collection_path, query))
        yield rows
        break if rows.empty?

        cursor = body.is_a?(Hash) ? body[settings[:cursor_key]] : nil
        break if cursor.blank?
      end
    end

    def each_link_strategy
      link = nil
      loop do
        rows, body = link ? fetch_rows(validated_link_path(link)) : fetch_rows(collection_path)
        yield rows
        break if rows.empty?

        link = body.is_a?(Hash) ? body[settings[:link_key]] : nil
        break if link.blank?
      end
    end

    # Next links are followed only within the configured host (a response
    # must not redirect the connector to an unvalidated target); the guard
    # re-validates the host on every hop.
    def validated_link_path(link)
      uri = URI.parse(link.to_s)
      unless uri.is_a?(URI::HTTP) && uri.host &&
             uri.host.downcase == base_uri.host.downcase &&
             uri.scheme == base_uri.scheme
        raise QueryError, "the next-page link points outside the configured API host; it was not followed"
      end

      uri.query ? "#{uri.path}?#{uri.query}" : uri.path
    rescue URI::InvalidURIError
      raise QueryError, "the next-page link is not a valid URL; it was not followed"
    end

    # --- Extraction -----------------------------------------------------

    def each_batch(cursor, limit, batch_size)
      cursor_column = validate_cursor_column(cursor)
      cursor_value = cursor&.fetch(:value)
      fetched = 0
      batch = []
      each_page do |rows|
        rows = filter_by_cursor(rows, cursor_column, cursor_value) if cursor_column
        rows.each do |row|
          batch << row
          fetched += 1
          raise QueryError, "row cap exceeded: more than #{settings[:max_rows]} rows" if fetched > settings[:max_rows]

          if batch.size >= batch_size
            yield ordered(batch, cursor_column)
            batch = []
          end
          break if limit && fetched >= limit
        end
        break if limit && fetched >= limit
      end
      yield ordered(batch, cursor_column) unless batch.empty?
    end

    def validate_cursor_column(cursor)
      return nil if cursor.nil?

      column = cursor.fetch(:column)
      raise ArgumentError, "invalid cursor column: #{column.inspect}" unless column.is_a?(String) && column.match?(CURSOR_COLUMN_RE)

      column
    end

    def filter_by_cursor(rows, column, value)
      rows.select do |row|
        raise QueryError, "cursor column #{column.inspect} missing in an API response row" unless row.key?(column)

        compare_values(row[column], value).positive?
      end
    end

    # Timestamps compare as instants (JSON carries them as ISO-8601
    # strings); anything else falls back to string comparison.
    def compare_values(a, b)
      time_a, time_b = as_time(a), as_time(b)
      return time_a <=> time_b if time_a && time_b

      a.to_s <=> b.to_s
    end

    def as_time(value)
      return value if value.is_a?(Time)
      return nil unless value.is_a?(String)

      Time.parse(value)
    rescue ArgumentError
      nil
    end

    # Batches are ordered by the cursor column so the pipeline's checkpoint
    # (rows.last) is the batch maximum.
    def ordered(batch, cursor_column)
      return batch unless cursor_column

      batch.sort_by { |row| sort_key(row[cursor_column]) }
    end

    def sort_key(value)
      time = as_time(value)
      time ? [ 0, time.to_f ] : [ 1, value.to_s ]
    end

    # --- Discovery ------------------------------------------------------

    def sample_rows
      rows, = fetch_rows(first_page_path)
      rows.first(DEFAULT_SAMPLE_SIZE)
    end

    def table_name
      @table_name ||= settings[:table_name] || derive_table_name
    end

    def derive_table_name
      stem = collection_path.split("/").reject(&:empty?).last.to_s
      base = stem.downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")
      base = "rest_api" if base.empty? || base.match?(/\A\d/)
      base.first(63)
    end

    def infer_columns(rows)
      return [] if rows.empty?

      taken = {}
      rows.flat_map(&:keys).uniq.map do |name|
        values = rows.filter_map { |row| row[name] }
        nullable = rows.any? { |row| !row.key?(name) || row[name].nil? }
        { name: normalize_column_name(name, taken), type: infer_type(values), nullable: nullable }
      end
    end

    # JSON keys become valid storage identifiers (same normalization as the
    # CSV connector); collisions are suffixed so every name is unique.
    def normalize_column_name(name, taken)
      normalized = name.to_s.strip.downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")
      normalized = "column_#{normalized}" if normalized.empty? || normalized.match?(/\A\d/)
      normalized = "#{normalized}_#{taken[normalized] += 1}" while taken[normalized]
      taken[normalized] = 0
      normalized
    end

    # Native JSON types map directly; strings are pattern-classified like
    # the CSV connector. The returned strings are information_schema-style
    # so SchemaManager::TYPE_MAP consumes them unchanged.
    def infer_type(values)
      return "text" if values.empty?
      return "boolean" if values.all? { |value| value == true || value == false }
      return "integer" if values.all? { |value| json_integer?(value) }
      return "numeric" if values.all? { |value| json_numeric?(value) }
      return "date" if values.all? { |value| value.is_a?(String) && value.match?(TYPE_PATTERNS["date"]) }
      return "timestamp" if values.all? { |value| value.is_a?(String) && value.match?(TYPE_PATTERNS["timestamp"]) }

      "text"
    end

    def json_integer?(value)
      value.is_a?(Integer) || (value.is_a?(String) && value.match?(/\A[+-]?\d+\z/))
    end

    def json_numeric?(value)
      value.is_a?(Integer) || value.is_a?(Float) ||
        (value.is_a?(String) && value.match?(/\A[+-]?\d*\.?\d+([eE][+-]?\d+)?\z/))
    end

    TYPE_PATTERNS = {
      "date" => /\A\d{4}-\d{2}-\d{2}\z/,
      "timestamp" => /\A\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?\z/
    }.freeze
  end
end
