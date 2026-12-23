# S-02 — A dimension (plan §10.2): a schema field exposed to reports for
# grouping and filtering, with a business name, a semantic data type and
# display metadata. The field must exist in the dataset's current schema
# snapshot and the declared type must be compatible with the column type
# (plan §18.4) — DataModeling::SchemaValidator is the single rule set both
# dimensions and metrics validate against.
#
# Tenant rule (plan §6.3): the organization is always derived server-side
# from the dataset, so a dimension can never be attached to another
# organization's dataset regardless of caller input.
class Dimension < ApplicationRecord
  DATA_TYPES = DataModeling::SchemaValidator::DIMENSION_DATA_TYPES

  belongs_to :organization
  belongs_to :dataset

  validates :name, :field_name, presence: true
  validates :name, uniqueness: { scope: :dataset_id, case_sensitive: false }
  validates :data_type, inclusion: { in: DATA_TYPES }
  validates :display_format, length: { maximum: 100 }
  validates :position, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :validate_against_schema

  before_validation do
    self.organization_id = dataset.organization_id if dataset
  end

  private

    def validate_against_schema
      errors_from DataModeling::SchemaValidator.new(schema_snapshot)
        .dimension_errors(field_name: field_name.to_s, data_type: data_type.to_s), attribute: :field_name
    end

    def schema_snapshot
      dataset.dataset_versions.find_by(version: dataset.current_version)&.schema_snapshot || {}
    end

    # The validator reports field and type problems as one list; the field
    # name is the attribute a user fixes first, so both land there.
    def errors_from(messages, attribute:)
      messages.each { |message| errors.add(attribute, message) }
    end
end
