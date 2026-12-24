module QueryEngine
  # Q-03 — the SQL-generation half of the engine (plan §11.1 "Parameterized
  # SQL Builder"): composes the Q-02 resolver outputs into one parameterized
  # SELECT against the analytics schema. Security shape (plan §11.4):
  #
  # - Values are bound only — every filter value and the limit reach the
  #   statement as numbered placeholders ($n) plus a binds array; no value
  #   is ever interpolated into the SQL text.
  # - Identifiers come from metadata only: columns are the resolvers'
  #   physical names (validated + adapter-quoted), tables are the storage
  #   names built from internal ids (I-03), aliases are the business names
  #   the metadata itself carries. Nothing client-sent becomes an
  #   identifier; a name that resolves to no metadata field is an error,
  #   never a column.
  # - Read-only by construction: the statement is a single SELECT — no
  #   mutation keyword has a code path, and the calculated-metric renderer
  #   only re-emits tokens the S-02 ExpressionValidator grammar already
  #   accepted (numbers, arithmetic operators, parentheses, metric names).
  #
  # Dimension filters become WHERE; metric filters become HAVING (a metric
  # aggregates, so it can only filter grouped results). GROUP BY carries
  # the query's dimensions whenever metrics are aggregated alongside them.
  class SqlBuilder
    BuiltQuery = Struct.new(:sql, :binds, :dataset, keyword_init: true)

    # Plan §10.3 — the controlled aggregation set; re-checked here as
    # defense in depth (SchemaValidator is the modeling-time gate).
    AGGREGATIONS = DataModeling::SchemaValidator::AGGREGATIONS

    SORT_DIRECTIONS = { "asc" => "ASC", "desc" => "DESC" }.freeze

    class << self
      def build(definition, organization:, authorizer: FieldAuthorizer::ALLOW_ALL)
        resolution = DatasetResolver.resolve(definition, organization: organization, authorizer: authorizer)
        dataset = resolution.dataset
        dimensions = DimensionResolver.resolve_all(definition, dataset: dataset, authorizer: authorizer)
        metrics = MetricResolver.resolve_all(definition, dataset: dataset, authorizer: authorizer)
        if dimensions.empty? && metrics.empty?
          raise ResolutionError.new(:empty_query, "the query selects no dimensions and no metrics")
        end

        joins = RelationshipResolver.plan(resolution.target, organization: organization, authorizer: authorizer)
        new(resolution.target, joins, dataset, authorizer).compose(definition, dimensions, metrics)
      end
    end

    def initialize(target, joins, dataset, authorizer)
      @target = target
      @joins = joins
      @dataset = dataset
      @authorizer = authorizer
      @binds = []
    end

    def compose(definition, dimensions, metrics)
      clauses = [ select_clause(dimensions, metrics), from_clause ]
      clauses << where_clause(definition.filters)
      clauses << group_clause(dimensions, metrics)
      clauses << having_clause(definition.filters)
      clauses << order_clause(definition.sort)
      limit_clause = limit_clause(definition.limit)
      clauses << limit_clause if limit_clause

      BuiltQuery.new(sql: clauses.compact.join(" "), binds: binds, dataset: dataset)
    end

    private

    attr_reader :target, :joins, :dataset, :authorizer, :binds

    def select_clause(dimensions, metrics)
      columns = dimensions.map { |dimension| "#{column_sql_of(dimension)} AS #{quote_alias(dimension.name)}" }
      columns.concat(metrics.map { |metric| "#{metric_sql(metric)} AS #{quote_alias(metric.name)}" })
      "SELECT #{columns.join(', ')}"
    end

    def from_clause
      if target.kind == :materialized
        "FROM #{quoted_analytics_table(target.table)}"
      else
        from = "FROM #{quoted_source_table(target.tables.first.table)} AS t0"
        join_steps = joins.each_with_index.map do |step, index|
          "INNER JOIN #{quoted_source_table(target.tables[index + 1].table)} AS t#{index + 1} " \
            "ON t#{index}.#{quote_column(step.left_key)} = t#{index + 1}.#{quote_column(step.right_key)}"
        end
        "#{from} #{join_steps.join(' ')}"
      end
    end

    def where_clause(filters)
      fragments = filter_fragments(filters, dimension_only: true)
      "WHERE #{fragments.map(&:sql).join(' AND ')}" if fragments.any?
    end

    def group_clause(dimensions, metrics)
      return unless metrics.any? && dimensions.any?

      "GROUP BY #{dimensions.map { |dimension| column_sql_of(dimension) }.join(', ')}"
    end

    def having_clause(filters)
      fragments = filter_fragments(filters, dimension_only: false)
      "HAVING #{fragments.map(&:sql).join(' AND ')}" if fragments.any?
    end

    def order_clause(sort)
      entries = sort.map do |entry|
        resolved, kind = resolve_reference(entry["field"])
        direction = SORT_DIRECTIONS[entry["direction"]]
        raise ResolutionError.new(:invalid_sort_direction,
                                  %(sort direction must be one of: #{SORT_DIRECTIONS.keys.join(', ')})) unless direction

        "#{field_sql_of(resolved, kind)} #{direction}"
      end
      "ORDER BY #{entries.join(', ')}" if entries.any?
    end

    def limit_clause(limit)
      return if limit.nil?

      binds << Integer(limit)
      "LIMIT $#{binds.size}"
    end

    # Dimension filters go to WHERE, metric filters to HAVING; each filter
    # is resolved and built in order so the placeholder numbering stays
    # consistent across both clauses.
    def filter_fragments(filters, dimension_only:)
      filters.filter_map do |filter|
        resolved, kind = resolve_reference(filter["field"])
        # A dimension aggregates nothing (WHERE); a metric does (HAVING).
        next nil if (kind == :metric) == dimension_only

        fragment = FilterBuilder.build(
          filter,
          column_sql: field_sql_of(resolved, kind),
          data_type: kind == :dimension ? resolved.data_type : nil,
          offset: binds.size
        )
        binds.concat(fragment.binds)
        fragment
      end
    end

    # A reference resolves to a dimension or a metric; dimensions win on a
    # name collision (the Validator's recorded rule), so the lookup order
    # mirrors it. Both resolvers run the authorizer (Q-02 AC 3), so a
    # denied field fails before any SQL exists.
    def resolve_reference(name)
      if dataset.dimensions.exists?(name: name)
        [ DimensionResolver.resolve_field(name, dataset: dataset, authorizer: authorizer), :dimension ]
      else
        [ MetricResolver.resolve_field(name, dataset: dataset, authorizer: authorizer), :metric ]
      end
    end

    def field_sql_of(resolved, kind)
      if kind == :dimension
        column_sql_of(resolved)
      elsif resolved.kind == :calculated
        render_expression(resolved.expression, resolved.dependencies)
      else
        aggregate_sql(resolved.aggregation, column_sql_of(resolved))
      end
    end

    def metric_sql(resolved)
      if resolved.kind == :calculated
        render_expression(resolved.expression, resolved.dependencies)
      else
        aggregate_sql(resolved.aggregation, column_sql_of(resolved))
      end
    end

    def column_sql_of(resolved)
      column_reference(resolved.column)
    end

    def aggregate_sql(aggregation, column_sql)
      case aggregation
      when "COUNT_DISTINCT" then "COUNT(DISTINCT #{column_sql})"
      when *AGGREGATIONS then "#{aggregation}(#{column_sql})"
      else
        raise ResolutionError.new(:unsupported_aggregation,
                                  %("#{aggregation}" is not a supported aggregation))
      end
    end

    # A calculated metric's expression is arithmetic over sibling metric
    # names; each name is replaced by its dependency's aggregate SQL (the
    # resolver resolved every dependency to a base metric). The grammar is
    # owned by the S-02 ExpressionValidator — its TOKEN regex is reused so
    # there is exactly one parser; anything the tokenizer cannot consume
    # (quotes, semicolons, SQL keywords) is a modeling-time rejection that
    # fails safely here instead of reaching SQL.
    def render_expression(expression, dependencies)
      tokenize(expression).map { |type, value| token_sql(type, value, dependencies) }.join(" ")
    end

    def tokenize(expression)
      tokens = []
      position = 0
      while (match = DataModeling::ExpressionValidator::TOKEN.match(expression.to_s, position))
        type = match[:number] ? :number : match[:ident] ? :ident : :op
        tokens << [ type, match[type] ]
        position = match.end(0)
      end
      return tokens if position == expression.to_s.length

      raise ResolutionError.new(:invalid_metric_expression,
                                "the metric expression contains unsupported characters")
    end

    def token_sql(type, value, dependencies)
      case type
      when :number then value
      when :op then value
      else
        dependency = dependencies[value.downcase]
        unless dependency
          raise ResolutionError.new(:unknown_field,
                                    %(the metric expression references "#{value}", which is not a resolved metric))
        end

        if dependency.kind == :calculated
          "(#{render_expression(dependency.expression, dependency.dependencies)})"
        else
          "(#{aggregate_sql(dependency.aggregation, column_reference(dependency.column))})"
        end
      end
    end

    # The physical column of a resolved field. On a materialized dataset
    # every field lives in the one analytics table; on a view dataset the
    # column is qualified with the join alias of the source table that
    # carries it — a name present in several tables is ambiguous and
    # refused, a name present in none is unknown (both are defense in
    # depth: the resolvers only hand over metadata names).
    def column_reference(name)
      return quote_column(name) if target.kind == :materialized

      indexes = target.tables.each_with_index.filter_map do |table, index|
        index if table.columns.any? { |column| column["name"] == name }
      end
      if indexes.size > 1
        raise ResolutionError.new(:ambiguous_field,
                                  %(the field "#{name}" exists in more than one source table))
      end
      if indexes.empty?
        raise ResolutionError.new(:unknown_field,
                                  %(the field "#{name}" does not exist in the query's source tables))
      end

      "t#{indexes.first}.#{quote_column(name)}"
    end

    def quote_column(name)
      Ingestion::SchemaManager.validate_identifier!(name)
      connection.quote_column_name(name)
    rescue ArgumentError
      raise ResolutionError.new(:unknown_field, %(the field "#{name}" is not a valid column reference))
    end

    def quote_alias(name)
      connection.quote_column_name(name)
    end

    def quoted_analytics_table(qualified)
      Ingestion::SchemaManager.quoted_table_name(qualified)
    end

    def quoted_source_table(data_table)
      Ingestion::SchemaManager.quoted_table_name(
        Ingestion::SchemaManager.analytics_table_name(data_table)
      )
    end

    def connection
      ActiveRecord::Base.connection
    end
  end
end
