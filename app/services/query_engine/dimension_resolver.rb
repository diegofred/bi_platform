module QueryEngine
  # Q-02 — resolves the definition's dimensions to physical columns (plan
  # §10.2 "resolver métricas y dimensiones"): a dimension name from the
  # validated definition maps to the schema field it exposes, its declared
  # semantic type and its groupable/filterable flags. Names resolve against
  # the dataset's own dimensions only — a name that exists on another
  # dataset is simply unknown here (T-02 rule).
  class DimensionResolver
    ResolvedDimension = Struct.new(:name, :column, :data_type, :groupable, :filterable, keyword_init: true)

    class << self
      # The grouping context: every requested dimension must be groupable
      # (Validator already enforces this; re-checked here because the
      # resolver is the last gate before SQL generation).
      def resolve_all(definition, dataset:, authorizer: FieldAuthorizer::ALLOW_ALL)
        definition.dimensions.map do |name|
          resolved = resolve_field(name, dataset: dataset, authorizer: authorizer)
          unless resolved.groupable
            raise ResolutionError.new(:field_not_groupable,
                                      %(dimension "#{name}" cannot be used for grouping))
          end

          resolved
        end
      end

      # Single-field resolution for filter and sort references (Q-03
      # composes dimensions and metrics through the two resolvers). A
      # non-groupable but filterable dimension resolves fine here — the
      # groupable rule belongs to the grouping context only.
      def resolve_field(name, dataset:, authorizer: FieldAuthorizer::ALLOW_ALL)
        dimension = dataset.dimensions.find_by(name: name)
        raise ResolutionError.new(:unknown_field,
                                  %("#{name}" is not a known dimension of the dataset)) unless dimension
        unless authorizer.field_authorized?(dimension)
          raise ResolutionError.new(:field_not_authorized,
                                    %(the field "#{name}" is not authorized for this user))
        end

        ResolvedDimension.new(name: dimension.name, column: dimension.field_name,
                              data_type: dimension.data_type, groupable: dimension.groupable,
                              filterable: dimension.filterable)
      end
    end
  end
end
