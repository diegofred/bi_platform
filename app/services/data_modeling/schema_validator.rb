module DataModeling
  # S-02 — the single validation rule set for dimensions and metrics
  # (plan §10.2/§10.3, §18.4): a field must exist in the dataset's schema
  # snapshot and its column type must be compatible with the declared
  # semantic type (dimension) or the controlled aggregation (metric).
  class SchemaValidator
    # Plan §10.3 — the only aggregations the MVP accepts.
    AGGREGATIONS = %w[SUM COUNT COUNT_DISTINCT AVG MIN MAX].freeze
    # Semantic types a dimension can declare (plan §10.2 "tipos de datos").
    DIMENSION_DATA_TYPES = %w[string number boolean date datetime].freeze

    NUMERIC_TYPES = /\A(?:smallint|integer|bigint|decimal|numeric|real|double precision|float|money|int\d|float\d)/.freeze
    TEMPORAL_TYPES = /\A(?:timestamp|date|time)/.freeze
    STRING_TYPES = /\A(?:text|character|varchar|char|uuid|json|jsonb)/.freeze
    BOOLEAN_TYPES = /\Abool/.freeze

    # schema_snapshot is a DatasetVersion schema_snapshot: a Hash with a
    # "tables" array of { "name" => ..., "columns" => [ { "name", "type" } ] }.
    def initialize(schema_snapshot)
      @columns = (schema_snapshot["tables"] || {}).each_with_object({}) do |table, index|
        (table["columns"] || []).each { |column| index[column["name"]] = column["type"].to_s }
      end
    end

    def field_exists?(field_name) = @columns.key?(field_name)

    def column_type(field_name) = @columns[field_name]

    def field_errors(field_name)
      return [] if field_exists?(field_name)

      [ "references the field \"#{field_name}\", which does not exist in the dataset schema" ]
    end

    def dimension_errors(field_name:, data_type:)
      errors = field_errors(field_name)
      # An unknown field has no column type to check the declaration against.
      return errors if errors.any?

      errors.push(*dimension_type_errors(field_name, data_type))
    end

    def metric_errors(field_name:, aggregation:)
      errors = field_errors(field_name)
      # COUNT and COUNT_DISTINCT accept any column type.
      return errors if aggregation == "COUNT" || aggregation == "COUNT_DISTINCT" || errors.any?

      unless aggregation_applicable?(field_name, aggregation)
        errors << "cannot apply #{aggregation} to \"#{field_name}\" " \
                  "(#{column_type(field_name)}): the field type is not compatible"
      end
      errors
    end

    private

    def dimension_type_errors(field_name, data_type)
      return [] if type_compatible?(column_type(field_name), data_type)

      [ "declares type #{data_type}, but the field \"#{field_name}\" is " \
        "#{column_type(field_name)}, which is not compatible" ]
    end

    def aggregation_applicable?(field_name, aggregation)
      case aggregation
      when "SUM", "AVG" then numeric?(field_name)
      when "MIN", "MAX" then orderable?(field_name)
      else false
      end
    end

    def type_compatible?(column_type, data_type)
      case data_type
      when "string" then column_type.match?(STRING_TYPES)
      when "number" then column_type.match?(NUMERIC_TYPES)
      when "boolean" then column_type.match?(BOOLEAN_TYPES)
      when "date", "datetime" then column_type.match?(TEMPORAL_TYPES)
      else false
      end
    end

    def numeric?(field_name) = column_type(field_name).match?(NUMERIC_TYPES)

    def orderable?(field_name)
      type = column_type(field_name)
      type.match?(NUMERIC_TYPES) || type.match?(STRING_TYPES) || type.match?(TEMPORAL_TYPES)
    end
  end

  # S-02 — controlled expression DSL for calculated metrics (plan §10.3:
  # "expresiones validadas o una DSL acotada; no permitir interpolación de
  # texto SQL sin validación"). An expression is arithmetic over numeric
  # literals, parentheses and references to sibling metrics of the same
  # dataset — nothing else. SQL keywords, quotes, semicolons, comments and
  # function calls are all rejected, so an arbitrary SQL string can never
  # reach the query builder.
  class ExpressionValidator
    TOKEN = /\G\s*(?:(?<number>\d+(?:\.\d+)?)|(?<ident>[A-Za-z_]\w*)|(?<op>[-+*\/()]))/.freeze

    # Returns the list of validation errors (empty when the expression is
    # valid). `siblings` are the dataset's other active metrics the
    # expression may reference; `self_name` is the metric being defined, so
    # a self-reference is reported instead of "unknown metric".
    def self.errors_for(expression, siblings:, self_name:)
      new(expression, siblings, self_name).errors
    end

    def initialize(expression, siblings, self_name)
      @expression = expression.to_s
      @siblings = siblings.index_by { |metric| metric.name.downcase }
      @self_name = self_name.to_s.downcase
    end

    def errors
      [ *grammar_errors, *reference_errors, *cycle_errors ]
    end

    # The metric names the expression references, downcased for
    # case-insensitive resolution (metric names are unique per dataset
    # case-insensitively).
    def referenced_names
      tokens.select { |type, _| type == :ident }.map { |_, value| value.downcase }
    end

    private

    # The identifiers as written, for error messages.
    def referenced_idents
      tokens.select { |type, _| type == :ident }.map { |_, value| value }
    end

    def tokens
      @tokens ||= begin
        list = []
        position = 0
        while (match = TOKEN.match(@expression, position))
          type, value =
            if match[:number]
              [ :number, match[:number] ]
            elsif match[:ident]
              [ :ident, match[:ident] ]
            else
              [ :op, match[:op] ]
            end
          list << [ type, value ]
          position = match.end(0)
        end
        @scan_end = position
        list
      end
    end

    # Whatever the tokenizer could not consume: unsupported characters, or
    # nothing.
    def remainder
      tokens
      @expression[@scan_end..].to_s
    end

    def grammar_errors
      errors = []
      # Any character the tokenizer does not know (quotes, semicolons,
      # comment markers, SQL keywords' symbols) is rejected outright.
      errors << "contains unsupported characters or an empty expression" if remainder.strip.present?
      errors.concat(parse_errors)
      errors
    end

    # Recursive-descent check of the arithmetic grammar:
    #   expression := term (("+" | "-") term)*
    #   term       := factor (("*" | "/") factor)*
    #   factor     := number | identifier | "(" expression ")" | ("+" | "-") factor
    def parse_errors
      @position = 0
      parse_expression
      return [] if @position == tokens.size

      [ "has an invalid structure" ]
    rescue ParseError
      [ "has an invalid structure" ]
    end

    def parse_expression
      parse_term
      while (token = peek) && token[0] == :op && token[1] =~ /\A[+-]\z/
        advance
        parse_term
      end
    end

    def parse_term
      parse_factor
      while (token = peek) && token[0] == :op && token[1] =~ /\A[*\/]\z/
        advance
        parse_factor
      end
    end

    def parse_factor
      token = peek
      raise ParseError if token.nil?

      case token[0]
      when :number, :ident then advance
      when :op
        if token[1] =~ /\A[+-]\z/
          advance
          return parse_factor
        end
        return parse_parenthesis if token[1] == "("

        raise ParseError
      end
    end

    def parse_parenthesis
      advance
      parse_expression
      token = peek
      raise ParseError unless token && token[0] == :op && token[1] == ")"

      advance
    end

    def peek = tokens[@position]

    def advance = @position += 1

    def reference_errors
      referenced_idents.filter_map do |ident|
        name = ident.downcase
        next "references \"#{ident}\", which is the metric being defined" if name == @self_name
        next unless @siblings[name].nil?

        "references \"#{ident}\", which is not an active metric of this dataset"
      end
    end

    # Defense in depth: a cycle can only form through records saved without
    # validation, but the query engine must never loop, so the reference
    # graph is walked before an expression is accepted.
    def cycle_errors
      return [] if reference_errors.any?

      reachable = referenced_names.to_set
      loop do
        expanded = reachable.dup.merge(
          reachable.flat_map { |name| references_of(@siblings[name]&.expression) }
        )
        break if expanded == reachable

        reachable = expanded
      end
      reachable.include?(@self_name) ? [ "would create a circular metric reference" ] : []
    end

    def references_of(expression)
      return [] if expression.blank?

      ExpressionValidator.new(expression, [], @self_name).referenced_names
    rescue StandardError
      []
    end

    class ParseError < StandardError
    end
  end
end
