# S-03 — A dataset relationship (plan §7.3 dataset_relationships): the
# validated join contract the Query Engine enforces (Q-02). Validation
# belongs to modeling, execution to the engine: keys must exist and be
# type-compatible on both datasets, cardinality comes from the allowlist,
# and the graph stays free of self-references, ambiguous active paths and
# cycles (DataModeling::RelationshipResolver is the single rule set the
# model applies to each candidate).
#
# Recorded fan-out rule (S-03 AC 4): a relationship whose traversal would
# fan out the base dataset's rows (one_to_many from the base, or the
# reverse traversal of a many_to_one) is accepted but flagged —
# RelationshipResolver.fans_out? marks it and the join planner refuses such
# plans — because the MVP has no aggregation-aware join rewriting and a
# fan-out join would silently inflate SUM/COUNT aggregates.
#
# Tenant rule (plan §6.3): the organization is always derived server-side
# from the source dataset, and the composite foreign keys enforce the same
# rule for both endpoints at the database level, so a cross-tenant
# relationship cannot exist even through a write that skips validations.
class DatasetRelationship < ApplicationRecord
  CARDINALITIES = %w[many_to_one one_to_many one_to_one].freeze
  # Key-based joins only (plan §10.3: no arbitrary SQL in the modeling
  # surface); expression-based relationships are post-MVP.
  RELATIONSHIP_TYPES = %w[foreign_key].freeze
  STATUSES = %w[active inactive].freeze
  # Unquoted identifier shape, so a key can never carry SQL syntax into the
  # engine's identifier quoting (Q-03).
  KEY_FORMAT = /\A[A-Za-z_][A-Za-z0-9_]*\z/

  belongs_to :organization
  belongs_to :dataset
  belongs_to :related_dataset, class_name: "Dataset"

  scope :active, -> { where(status: "active") }

  validates :status, inclusion: { in: STATUSES }
  validates :source_key, :target_key, presence: true, format: KEY_FORMAT
  validate :validate_relationship_type
  validate :validate_cardinality
  validate :validate_endpoints
  validate :validate_keys_against_schemas
  validate :validate_graph

  before_validation do
    self.organization_id = dataset.organization_id if dataset
  end

  private

    # The MVP join mechanism is an allowlist of one; the details entry
    # carries the stable :unsupported_relationship_type code.
    def validate_relationship_type
      return if RELATIONSHIP_TYPES.include?(relationship_type)

      errors.add(:relationship_type, :unsupported_relationship_type,
                 message: "\"#{relationship_type}\" is not a supported relationship type " \
                          "(supported: #{RELATIONSHIP_TYPES.join(', ')})")
    end

    # AC 3: only the three cardinalities are accepted; the details entry
    # carries the stable :unsupported_cardinality code.
    def validate_cardinality
      return if CARDINALITIES.include?(cardinality)

      errors.add(:cardinality, :unsupported_cardinality,
                 message: "\"#{cardinality}\" is not a supported cardinality " \
                          "(supported: #{CARDINALITIES.join(', ')})")
    end

    # A relationship connects two different datasets of the same
    # organization (plan §7.3: no cross-tenant, no self-referential graphs).
    def validate_endpoints
      return if dataset.blank? || related_dataset.blank?

      if related_dataset.equal?(dataset) || (related_dataset_id.present? && related_dataset_id == dataset_id)
        errors.add(:related_dataset, "cannot be the dataset itself")
      end
      return if organization_id.blank? || organization_id == related_dataset.organization_id

      errors.add(:related_dataset, "belongs to another organization")
    end

    # AC 2: keys must exist in each dataset's current schema snapshot and be
    # type-compatible for an equality join (plan §18.4).
    def validate_keys_against_schemas
      return if source_key.blank? || target_key.blank?

      source_validator = DataModeling::SchemaValidator.new(source_schema_snapshot)
      target_validator = DataModeling::SchemaValidator.new(target_schema_snapshot)
      errors_from source_validator.field_errors(source_key.to_s), attribute: :source_key
      errors_from target_validator.field_errors(target_key.to_s), attribute: :target_key
      return if errors[:source_key].any? || errors[:target_key].any?

      return if DataModeling::RelationshipResolver.keys_type_compatible?(
        source_validator.column_type(source_key.to_s), target_validator.column_type(target_key.to_s)
      )

      errors.add(:source_key,
                 "and target_key are not type-compatible for an equality join " \
                 "(#{source_validator.column_type(source_key.to_s)} vs " \
                 "#{target_validator.column_type(target_key.to_s)})")
    end

    # Graph-level rules (cycles, ambiguous active paths) live in the
    # resolver; the model applies them to the candidate before persisting.
    # Inactive relationships are history, not join paths, so they skip the
    # graph rules.
    def validate_graph
      return if dataset.blank? || related_dataset.blank? || status != "active"

      DataModeling::RelationshipResolver.new(candidate_scope).graph_errors
                                        .each { |message| errors.add(:base, message) }
    end

    # The organization's active relationships with the candidate in place of
    # its persisted self, so the rules see the graph as it would become.
    def candidate_scope
      scope = self.class.active.where(organization_id: organization_id)
      scope = scope.where.not(id: id) if persisted?
      scope.to_a + [ self ]
    end

    def source_schema_snapshot
      schema_snapshot_for(dataset)
    end

    def target_schema_snapshot
      schema_snapshot_for(related_dataset)
    end

    def schema_snapshot_for(target)
      target&.dataset_versions&.find_by(version: target.current_version)&.schema_snapshot || {}
    end

    def errors_from(messages, attribute:)
      messages.each { |message| errors.add(attribute, message) }
    end
end
