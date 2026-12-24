module QueryEngine
  # Q-02 — resolves the definition's metrics to physical columns and
  # aggregations (plan §10.2/§10.3). A base metric resolves to its schema
  # field plus the controlled aggregation; a calculated metric resolves to
  # its validated expression plus the transitive resolution of every
  # sibling metric it references — each dependency ends in a base metric's
  # (column, aggregation) pair, so SQL generation (Q-03) never has to parse
  # the expression's identifiers again.
  #
  # Only active metrics resolve (deactivation hides a metric from new
  # queries without deleting it, S-02), and names resolve against the
  # dataset's own metrics only (T-02 rule).
  class MetricResolver
    ResolvedMetric = Struct.new(:name, :kind, :aggregation, :column, :expression, :dependencies,
                                keyword_init: true)

    class << self
      def resolve_all(definition, dataset:, authorizer: FieldAuthorizer::ALLOW_ALL)
        definition.metrics.map { |name| resolve_field(name, dataset: dataset, authorizer: authorizer) }
      end

      # Single-field resolution for filter and sort references on metrics.
      def resolve_field(name, dataset:, authorizer: FieldAuthorizer::ALLOW_ALL)
        metric = dataset.metrics.active.find_by(name: name)
        raise ResolutionError.new(:unknown_field,
                                  %("#{name}" is not a known metric of the dataset)) unless metric
        unless authorizer.field_authorized?(metric)
          raise ResolutionError.new(:field_not_authorized,
                                    %(the field "#{name}" is not authorized for this user))
        end

        resolve_metric(metric, dataset: dataset, authorizer: authorizer)
      end

      private

      def resolve_metric(metric, dataset:, authorizer:)
        if metric.expression.present?
          ResolvedMetric.new(name: metric.name, kind: :calculated, aggregation: nil, column: nil,
                             expression: metric.expression,
                             dependencies: dependencies_for(metric, dataset, authorizer))
        else
          ResolvedMetric.new(name: metric.name, kind: :base, aggregation: metric.aggregation,
                             column: metric.field_name, expression: nil, dependencies: {})
        end
      end

      # Transitive resolution of a calculated metric's references. The
      # expression validator rejects cycles and unknown references at
      # modeling time; the walk is defense in depth, because the engine
      # must never loop or emit SQL for an unresolvable reference.
      def dependencies_for(metric, dataset, authorizer)
        index = dataset.metrics.active.index_by { |candidate| candidate.name.downcase }
        resolved = {}
        expand(metric.expression, index, authorizer, resolved, [ metric.name.downcase ])
        resolved
      end

      def expand(expression, index, authorizer, resolved, path)
        referenced_names(expression).each do |ref|
          next if resolved.key?(ref)
          if path.include?(ref)
            raise ResolutionError.new(:circular_metric_reference,
                                      "metric expression would create a circular reference " \
                                      "(#{(path + [ ref ]).join(' -> ')})")
          end

          dependency = index[ref]
          unless dependency
            raise ResolutionError.new(:unknown_field,
                                      %(references "#{ref}", which is not an active metric of the dataset))
          end
          unless authorizer.field_authorized?(dependency)
            raise ResolutionError.new(:field_not_authorized,
                                      %(the field "#{ref}" is not authorized for this user))
          end

          resolved[ref] =
            if dependency.expression.present?
              expand_nested(dependency, index, authorizer, resolved, path + [ ref ])
            else
              ResolvedMetric.new(name: dependency.name, kind: :base, aggregation: dependency.aggregation,
                                 column: dependency.field_name, expression: nil, dependencies: {})
            end
        end
        resolved
      end

      def expand_nested(dependency, index, authorizer, resolved, path)
        nested = {}
        expand(dependency.expression, index, authorizer, nested, path)
        ResolvedMetric.new(name: dependency.name, kind: :calculated, aggregation: nil, column: nil,
                           expression: dependency.expression, dependencies: nested)
      end

      # The referenced metric names of a validated expression, downcased
      # (metric names are unique per dataset case-insensitively). The
      # ExpressionValidator tokenizer is the single parser; nothing here
      # re-implements expression grammar.
      def referenced_names(expression)
        DataModeling::ExpressionValidator.new(expression, [], "").referenced_names
      end
    end
  end
end
