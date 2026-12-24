module QueryEngine
  # Q-03 — translates one validated filter (plan §11.3 operators) into a SQL
  # fragment plus its bind values. Values are data, never code: every value
  # reaches the statement as a numbered placeholder ($n) and a bind, so a
  # hostile string can only ever match or fail to match, never execute.
  # Identifiers never pass through here — the caller (SqlBuilder) supplies
  # the already-quoted column expression resolved from metadata.
  #
  # The operator set is the §11.3 allowlist (re-checked here as defense in
  # depth; Validator is the first gate). `contains` escapes the LIKE
  # wildcards in the value, so a user's "%" or "_" matches literally instead
  # of widening the filter.
  class FilterBuilder
    Fragment = Struct.new(:sql, :binds, keyword_init: true)

    COMPARISON_SQL = {
      "equals" => "=", "not_equals" => "<>",
      "greater_than" => ">", "greater_than_or_equal" => ">=",
      "less_than" => "<", "less_than_or_equal" => "<="
    }.freeze

    # The escape character for the contains pattern. "!" avoids the
    # backslash's double meaning (SQL literal escape and LIKE escape).
    LIKE_ESCAPE = "!"

    class << self
      def build(filter, column_sql:, data_type: nil, offset: 0)
        operator = filter["operator"]
        value = filter["value"]

        case operator
        when *Validator::NULL_OPERATORS
          null_fragment(operator, column_sql, value)
        when *Validator::LIST_OPERATORS
          list_fragment(operator, column_sql, value, data_type, offset)
        when "between"
          between_fragment(column_sql, value, data_type, offset)
        when "contains"
          contains_fragment(column_sql, value, data_type, offset)
        when *COMPARISON_SQL.keys
          comparison_fragment(operator, column_sql, value, data_type, offset)
        else
          raise ResolutionError.new(:unsupported_operator,
                                    %("#{operator}" is not an allowed operator))
        end
      end

      private

      def null_fragment(operator, column_sql, value)
        if value.present?
          raise ResolutionError.new(:invalid_filter_value, "#{operator} does not take a value")
        end

        keyword = operator == "is_null" ? "IS NULL" : "IS NOT NULL"
        Fragment.new(sql: "#{column_sql} #{keyword}", binds: [])
      end

      def list_fragment(operator, column_sql, value, data_type, offset)
        unless value.is_a?(Array) && value.present?
          raise ResolutionError.new(:invalid_filter_value,
                                    "#{operator} takes a non-empty array of values")
        end

        placeholders = value.each_with_index.map { |_entry, index| placeholder(offset + index + 1, data_type) }
        keyword = operator == "in" ? "IN" : "NOT IN"
        Fragment.new(sql: "#{column_sql} #{keyword} (#{placeholders.join(', ')})",
                     binds: value.dup)
      end

      def between_fragment(column_sql, value, data_type, offset)
        unless value.is_a?(Array) && value.size == 2
          raise ResolutionError.new(:invalid_filter_value, "between takes exactly two values")
        end

        Fragment.new(
          sql: "#{column_sql} BETWEEN #{placeholder(offset + 1, data_type)} " \
               "AND #{placeholder(offset + 2, data_type)}",
          binds: value.dup
        )
      end

      def contains_fragment(column_sql, value, data_type, offset)
        unless data_type == "string"
          raise ResolutionError.new(:incompatible_value_type, "contains requires a string field")
        end
        unless value.is_a?(String)
          raise ResolutionError.new(:incompatible_value_type, "contains expects a string value")
        end

        pattern = "%#{escape_like(value)}%"
        Fragment.new(sql: "#{column_sql} ILIKE #{placeholder(offset + 1)} ESCAPE '#{LIKE_ESCAPE}'",
                     binds: [ pattern ])
      end

      def comparison_fragment(operator, column_sql, value, data_type, offset)
        Fragment.new(sql: "#{column_sql} #{COMPARISON_SQL[operator]} #{placeholder(offset + 1, data_type)}",
                     binds: [ value ])
      end

      # The §11.4 values-as-binds rule with the Q-01/Q-03 split for temporal
      # values: the Validator accepts any non-empty string for a date or
      # datetime field, so the cast happens here — the placeholder is typed
      # and an unparseable string fails safely at execution (Q-04 records
      # it), never silently.
      def placeholder(index, data_type = nil)
        cast = case data_type
        when "date" then "::date"
        when "datetime" then "::timestamp"
        end
        "$#{index}#{cast}"
      end

      def escape_like(value)
        value.gsub(LIKE_ESCAPE, LIKE_ESCAPE * 2)
             .gsub("%", "#{LIKE_ESCAPE}%")
             .gsub("_", "#{LIKE_ESCAPE}_")
      end
    end
  end
end
