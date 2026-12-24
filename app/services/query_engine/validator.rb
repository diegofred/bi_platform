module QueryEngine
  # Q-01 — semantic validation of a Definition against organization metadata
  # (plan §11.3/§11.4): the dataset must exist in the caller's organization
  # (resolved server-side, never from the payload), every referenced field
  # must be a known dimension or active metric of that dataset, operators
  # come only from the §11.3 allowlist, and payload/filter/sort sizes are
  # bounded. Validation is pure: it never builds or executes SQL, so a
  # hostile payload can only ever produce an error, never a query.
  class Validator
    # Plan §11.3 — the only filter operators the engine accepts.
    OPERATORS = %w[equals not_equals greater_than greater_than_or_equal
                   less_than less_than_or_equal between in not_in contains
                   is_null is_not_null].freeze
    SORT_DIRECTIONS = %w[asc desc].freeze
    NULL_OPERATORS = %w[is_null is_not_null].freeze
    LIST_OPERATORS = %w[in not_in].freeze

    # §11.4 size limits. The payload bound keeps hostile bodies out of the
    # parser; the entry bounds keep generated SQL and GROUP BY lists bounded.
    MAX_PAYLOAD_BYTES = 65_536
    MAX_DIMENSIONS = 20
    MAX_METRICS = 20
    MAX_FILTERS = 20
    MAX_SORTS = 5
    MAX_LIST_VALUES = 1_000
    MAX_LIMIT = 10_000

    # One validation failure: a stable code (spec matrix / API contract) plus
    # a human-readable message.
    Issue = Struct.new(:code, :message, keyword_init: true) do
      def to_s = message
    end

    Result = Struct.new(:definition, :errors, keyword_init: true) do
      def valid? = errors.empty?
    end

    class << self
      def validate(payload, organization:)
        new(payload, organization: organization).validate
      end
    end

    def initialize(payload, organization:)
      @payload = payload
      @organization = organization
      @errors = []
    end

    def validate
      return stop(definition: nil) if payload_too_large?

      definition = build_definition
      return stop(definition: nil) unless definition

      validate_counts(definition)
      dataset = resolve_dataset(definition)
      return stop(definition: definition) unless dataset

      fields = field_index(dataset)
      validate_dimensions(definition, fields)
      validate_metrics(definition, fields)
      validate_sort(definition, fields)
      validate_limit(definition)
      validate_filters(definition, fields)

      Result.new(definition: definition, errors: @errors)
    end

    private

    def payload_too_large?
      size = @payload.is_a?(String) ? @payload.bytesize : @payload.to_json.bytesize
      return false unless size > MAX_PAYLOAD_BYTES

      @errors << issue(:payload_too_large,
                       "payload exceeds the maximum size of #{MAX_PAYLOAD_BYTES} bytes")
      true
    end

    def build_definition
      Definition.from_payload(@payload)
    rescue Definition::Malformed => e
      @errors << issue(e.code, e.message)
      nil
    end

    def validate_counts(definition)
      check_count(definition.dimensions, MAX_DIMENSIONS, :too_many_dimensions)
      check_count(definition.metrics, MAX_METRICS, :too_many_metrics)
      check_count(definition.filters, MAX_FILTERS, :too_many_filters)
      check_count(definition.sort, MAX_SORTS, :too_many_sorts)
    end

    def check_count(entries, max, code)
      return unless entries.size > max

      @errors << issue(code, "at most #{max} entries are allowed (got #{entries.size})")
    end

    # The dataset is resolved inside the caller's organization only; a slug
    # that exists in another organization is simply unknown here (T-02 rule).
    def resolve_dataset(definition)
      dataset = @organization.datasets.find_by(slug: definition.dataset)
      return dataset if dataset

      @errors << issue(:unknown_dataset,
                       "dataset \"#{definition.dataset}\" does not exist in this organization")
      nil
    end

    # Dimensions and active metrics share the field namespace; a dimension
    # wins on a name collision (metrics aggregate, dimensions describe).
    def field_index(dataset)
      dataset.metrics.active.index_by(&:name)
        .merge(dataset.dimensions.index_by(&:name))
    end

    def validate_dimensions(definition, fields)
      definition.dimensions.each do |name|
        field = fields[name]
        unless field.is_a?(Dimension)
          @errors << unknown_field_issue(name)
          next
        end
        next if field.groupable

        @errors << issue(:field_not_groupable,
                         "dimension \"#{name}\" cannot be used for grouping")
      end
    end

    def validate_metrics(definition, fields)
      definition.metrics.each do |name|
        next if fields[name].is_a?(Metric)

        @errors << unknown_field_issue(name)
      end
    end

    def validate_sort(definition, fields)
      definition.sort.each do |entry|
        @errors << unknown_field_issue(entry["field"]) unless fields.key?(entry["field"])
        next if SORT_DIRECTIONS.include?(entry["direction"])

        @errors << issue(:invalid_sort_direction,
                         "sort direction must be one of: #{SORT_DIRECTIONS.join(', ')}")
      end
    end

    def validate_limit(definition)
      return if definition.limit.nil? || definition.limit <= MAX_LIMIT

      @errors << issue(:limit_too_large,
                       "limit exceeds the maximum of #{MAX_LIMIT}")
    end

    def validate_filters(definition, fields)
      definition.filters.each do |filter|
        field = fields[filter["field"]]
        @errors << unknown_field_issue(filter["field"]) unless field
        if field.is_a?(Dimension) && !field.filterable
          @errors << issue(:field_not_filterable,
                           "dimension \"#{filter["field"]}\" cannot be used for filtering")
        end
        @errors.push(*operator_value_issues(filter, field))
      end
    end

    def operator_value_issues(filter, field)
      operator = filter["operator"]
      value = filter["value"]
      issues = []
      unless OPERATORS.include?(operator)
        issues << issue(:unsupported_operator,
                        "\"#{operator}\" is not an allowed operator (allowed: #{OPERATORS.join(', ')})")
        return issues
      end

      issues << null_operator_issues(operator, value)
      issues << list_operator_issues(operator, field, value)
      issues << between_operator_issues(operator, field, value)
      issues << contains_operator_issues(operator, field, value)
      issues << scalar_operator_issues(operator, field, value)
      issues.compact
    end

    def null_operator_issues(operator, value)
      return unless NULL_OPERATORS.include?(operator)
      return if value.nil?

      issue(:invalid_filter_value, "#{operator} does not take a value")
    end

    def list_operator_issues(operator, field, value)
      return unless LIST_OPERATORS.include?(operator)

      unless value.is_a?(Array) && value.present?
        return issue(:invalid_filter_value, "#{operator} takes a non-empty array of values")
      end
      return issue(:list_too_large,
                   "#{operator} accepts at most #{MAX_LIST_VALUES} values") if value.size > MAX_LIST_VALUES

      value.filter_map { |entry| value_type_issue(field, entry) }.first
    end

    def between_operator_issues(operator, field, value)
      return unless operator == "between"

      unless value.is_a?(Array) && value.size == 2
        return issue(:invalid_filter_value, "between takes exactly two values")
      end

      value.filter_map { |entry| value_type_issue(field, entry) }.first
    end

    def contains_operator_issues(operator, field, value)
      return unless operator == "contains"

      unless field.is_a?(Dimension) && field.data_type == "string"
        return issue(:incompatible_value_type, "contains requires a string field")
      end

      value_type_issue(field, value)
    end

    def scalar_operator_issues(operator, field, value)
      return if NULL_OPERATORS.include?(operator) || LIST_OPERATORS.include?(operator) ||
                operator == "between" || operator == "contains"

      value_type_issue(field, value)
    end

    # The declared semantic type of the field decides what a value may be:
    # metrics aggregate numbers, dimensions follow their data_type. Values
    # are data, never code — a hostile string is still just a string and is
    # bound as a parameter downstream (Q-03).
    def value_type_issue(field, value)
      return issue(:incompatible_value_type, "value is required") if value.nil?

      case field
      when Dimension then dimension_value_issue(field, value)
      when Metric then numeric_value_issue(value)
      end
    end

    def dimension_value_issue(dimension, value)
      case dimension.data_type
      when "string" then class_value_issue(value, String, "a string")
      when "number" then numeric_value_issue(value)
      when "boolean" then class_value_issue(value, [ TrueClass, FalseClass ], "true or false")
      when "date", "datetime" then temporal_value_issue(value)
      end
    end

    def numeric_value_issue(value)
      class_value_issue(value, Numeric, "a number")
    end

    def class_value_issue(value, klass, expectation)
      return if Array(klass).any? { |type| value.is_a?(type) }

      issue(:incompatible_value_type, "expects #{expectation}")
    end

    # Dates/datetimes are accepted as non-empty strings; format coercion and
    # binding happen at SQL build/execution time (Q-03/Q-04).
    def temporal_value_issue(value)
      return if value.is_a?(String) && value.present?

      issue(:incompatible_value_type, "expects a date or datetime string")
    end

    def unknown_field_issue(name)
      issue(:unknown_field, "references the field \"#{name}\", " \
                            "which is not a known dimension or metric of the dataset")
    end

    def issue(code, message)
      Issue.new(code: code, message: message)
    end

    def stop(definition:)
      Result.new(definition: definition, errors: @errors)
    end
  end
end
