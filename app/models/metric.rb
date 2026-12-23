# S-02 — A metric (plan §10.2/§10.3): an aggregation over a schema field or a
# calculated expression. Base metrics carry field_name + aggregation from the
# §10.3 allowlist; calculated metrics carry a controlled-DSL expression
# referencing sibling metrics of the same dataset — arbitrary SQL strings are
# rejected (plan §10.3, §18.4). DataModeling::SchemaValidator is the single
# rule set both dimensions and metrics validate against.
#
# Deactivation (is_active=false) hides a metric from new queries without
# deleting the row, so existing reports keep their history.
#
# Tenant rule (plan §6.3): the organization is always derived server-side
# from the dataset.
class Metric < ApplicationRecord
  AGGREGATIONS = DataModeling::SchemaValidator::AGGREGATIONS

  belongs_to :organization
  belongs_to :dataset

  scope :active, -> { where(is_active: true) }

  validates :name, presence: true
  validates :name, uniqueness: { scope: :dataset_id, case_sensitive: false }
  validates :format, :expression, length: { maximum: 2_000 }
  validate :validate_shape
  validate :validate_aggregation
  validate :validate_schema_compatibility

  before_validation do
    self.organization_id = dataset.organization_id if dataset
  end

  private

    # Exactly one of the two metric shapes: a base metric references a schema
    # field with a controlled aggregation; a calculated metric carries a
    # validated expression and no base aggregation.
    def validate_shape
      if expression.present?
        errors.add(:aggregation, "cannot be combined with an expression") if aggregation.present?
        errors.add(:field_name, "cannot be combined with an expression") if field_name.present?
        validate_expression
      else
        errors.add(:field_name, "must reference a schema field") if field_name.blank?
        errors.add(:aggregation, "is required for a base metric") if aggregation.blank?
      end
    end

    # AC 1: only the six §10.3 aggregations are accepted; the details entry
    # carries the stable :unsupported_aggregation code.
    def validate_aggregation
      return if expression.present? || aggregation.blank? || AGGREGATIONS.include?(aggregation)

      errors.add(:aggregation, :unsupported_aggregation,
                 message: "\"#{aggregation}\" is not a supported aggregation " \
                          "(supported: #{AGGREGATIONS.join(', ')})")
    end

    def validate_expression
      DataModeling::ExpressionValidator
        .errors_for(expression, siblings: sibling_metrics, self_name: name.to_s)
        .each { |message| errors.add(:expression, message) }
    end

    def sibling_metrics
      dataset.metrics.active.where.not(name: name)
    end

    def validate_schema_compatibility
      return if expression.present? || field_name.blank?

      errors_from DataModeling::SchemaValidator.new(schema_snapshot)
        .metric_errors(field_name: field_name.to_s, aggregation: aggregation.to_s), attribute: :field_name
    end

    def schema_snapshot
      dataset.dataset_versions.find_by(version: dataset.current_version)&.schema_snapshot || {}
    end

    def errors_from(messages, attribute:)
      messages.each { |message| errors.add(attribute, message) }
    end
end
