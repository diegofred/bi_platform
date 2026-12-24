module QueryEngine
  # Q-01 — the structured query definition (plan §11.2) as an immutable Ruby
  # object. This class owns the payload's *shape*: it normalizes the §11.2
  # keys and rejects malformed structures with stable error codes. Semantic
  # validation against organization metadata (known dataset, known fields,
  # the §11.3 operator allowlist, size limits) lives in QueryEngine::Validator.
  class Definition
    # Raised for structurally invalid payloads. `code` is a stable symbol the
    # API surfaces (plan §15: consistent JSON errors).
    Malformed = Class.new(StandardError) do
      attr_reader :code

      def initialize(code, message)
        @code = code
        super(message)
      end
    end

    attr_reader :raw, :dataset, :dimensions, :metrics, :filters, :sort, :limit

    # Accepts a string-keyed Hash (or a JSON string, which is parsed first);
    # symbol keys are normalized so Ruby callers and parsed JSON payloads are
    # the same state, mirroring the Dataset definition handling.
    def self.from_payload(payload)
      payload = JSON.parse(payload) if payload.is_a?(String)
      new(payload)
    rescue JSON::ParserError
      raise Malformed.new(:malformed_definition, "payload is not valid JSON")
    end

    def initialize(payload)
      unless payload.is_a?(Hash)
        raise Malformed.new(:malformed_definition, "payload must be a JSON object")
      end

      payload = payload.transform_keys(&:to_s)
      @raw = payload
      @dataset = string_field(payload, "dataset", :invalid_dataset)
      @dimensions = string_array(payload, "dimensions", :invalid_dimensions)
      @metrics = string_array(payload, "metrics", :invalid_metrics)
      @filters = filter_array(payload)
      @sort = sort_array(payload)
      @limit = limit_value(payload)
    end

    # Serialized payload size for the §11.4 payload-size limit; the Validator
    # checks it before any other work so oversized payloads are rejected
    # without being parsed further.
    def payload_bytes
      raw.to_json.bytesize
    end

    private

    def string_field(payload, key, code)
      value = payload[key]
      unless value.is_a?(String) && value.present?
        raise Malformed.new(code, "#{key} must be a non-empty string")
      end

      value
    end

    def string_array(payload, key, code)
      value = payload.fetch(key, [])
      unless value.is_a?(Array) && value.all? { |entry| entry.is_a?(String) && entry.present? }
        raise Malformed.new(code, "#{key} must be an array of non-empty strings")
      end

      value
    end

    def filter_array(payload)
      raw = payload.fetch("filters", [])
      filters = raw.is_a?(Array) ? raw.map { |filter| filter.is_a?(Hash) ? filter.transform_keys(&:to_s) : filter } : raw
      unless filters.is_a?(Array) && filters.all? { |filter| valid_filter_shape?(filter) }
        raise Malformed.new(:invalid_filters, "filters must be an array of {field, operator, value} objects")
      end

      filters.map do |filter|
        { "field" => filter["field"], "operator" => filter["operator"], "value" => filter["value"] }
      end
    end

    def valid_filter_shape?(filter)
      filter.is_a?(Hash) && (filter.keys - %w[field operator value]).empty? &&
        filter["field"].is_a?(String) && filter["field"].present? &&
        filter["operator"].is_a?(String) && filter["operator"].present?
    end

    def sort_array(payload)
      raw = payload.fetch("sort", [])
      sort = raw.is_a?(Array) ? raw.map { |entry| entry.is_a?(Hash) ? entry.transform_keys(&:to_s) : entry } : raw
      unless sort.is_a?(Array) && sort.all? { |entry| valid_sort_shape?(entry) }
        raise Malformed.new(:invalid_sort, "sort must be an array of {field, direction} objects")
      end

      sort.map do |entry|
        { "field" => entry["field"], "direction" => entry["direction"] }
      end
    end

    def valid_sort_shape?(entry)
      entry.is_a?(Hash) && (entry.keys - %w[field direction]).empty? &&
        entry["field"].is_a?(String) && entry["field"].present? &&
        entry["direction"].is_a?(String) && entry["direction"].present?
    end

    def limit_value(payload)
      limit = payload["limit"]
      return nil if limit.nil?
      raise Malformed.new(:invalid_limit, "limit must be a positive integer") unless limit.is_a?(Integer) && limit.positive?

      limit
    end
  end
end
