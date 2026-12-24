module DataModeling
  # S-05 — Schema/field validation results for a dataset (plan §15 validate
  # endpoint). Pure read-only reporting: it re-runs the single S-02 rule set
  # (SchemaValidator / ExpressionValidator) over the dataset's dimensions and
  # metrics against the current version's schema snapshot, and checks each
  # relationship's keys against both endpoints' snapshots — the same rules
  # the models enforce on write, reported here so the UI can show the state
  # of the whole model at once. It never mutates anything.
  class DatasetValidator
    def initialize(dataset)
      @dataset = dataset
    end

    # Returns { valid:, dimensions:, metrics:, relationships: } where each
    # entry carries its errors list (empty when the field is valid).
    def call
      results = {
        valid: true,
        dimensions: dimension_results,
        metrics: metric_results,
        relationships: relationship_results
      }
      results[:valid] = results.values_at(:dimensions, :metrics, :relationships)
                               .flatten.all? { |entry| entry[:errors].empty? }
      results
    end

    private

    attr_reader :dataset

    def dimension_results
      dataset.dimensions.order(:position, :name).map do |dimension|
        { id: dimension.id, name: dimension.name, field_name: dimension.field_name,
          errors: validator.dimension_errors(field_name: dimension.field_name.to_s,
                                             data_type: dimension.data_type.to_s) }
      end
    end

    def metric_results
      dataset.metrics.order(:name).map do |metric|
        { id: metric.id, name: metric.name, is_active: metric.is_active,
          errors: metric_errors(metric) }
      end
    end

    def metric_errors(metric)
      if metric.expression.present?
        ExpressionValidator.errors_for(
          metric.expression, siblings: dataset.metrics.active.where.not(name: metric.name),
                             self_name: metric.name.to_s
        )
      else
        validator.metric_errors(field_name: metric.field_name.to_s, aggregation: metric.aggregation.to_s)
      end
    end

    def relationship_results
      dataset.dataset_relationships.order(:id).map do |relationship|
        { id: relationship.id, related_dataset: relationship.related_dataset.name,
          source_key: relationship.source_key, target_key: relationship.target_key,
          errors: relationship_errors(relationship) }
      end
    end

    def relationship_errors(relationship)
      source = SchemaValidator.new(schema_snapshot_for(relationship.dataset))
      target = SchemaValidator.new(schema_snapshot_for(relationship.related_dataset))
      errors = []
      unless source.field_exists?(relationship.source_key.to_s)
        errors << "source_key \"#{relationship.source_key}\" does not exist in the dataset schema"
      end
      unless target.field_exists?(relationship.target_key.to_s)
        errors << "target_key \"#{relationship.target_key}\" does not exist in " \
                  "#{relationship.related_dataset.name}'s schema"
      end
      return errors if errors.any?
      return errors if RelationshipResolver.keys_type_compatible?(
        source.column_type(relationship.source_key.to_s), target.column_type(relationship.target_key.to_s)
      )

      errors << "source_key and target_key are not type-compatible for an equality join " \
                "(#{source.column_type(relationship.source_key.to_s)} vs " \
                "#{target.column_type(relationship.target_key.to_s)})"
    end

    def schema_snapshot_for(target)
      target&.dataset_versions&.find_by(version: target.current_version)&.schema_snapshot || {}
    end

    def validator
      @validator ||= SchemaValidator.new(schema_snapshot_for(dataset))
    end
  end
end
