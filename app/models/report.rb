# R-01 — A report (plan §7.4 reports, §12.3): the persisted, executable
# analysis unit. It stores the dataset (and the version it was built
# against, §12.3 "Dataset y versión"), the Q-01 query definition, the
# visualization choice and its options, and is runnable independently of
# any dashboard.
#
# Tenant rule (plan §6.3): the report's organization is never taken from
# client input — the controller builds it inside Current.organization, the
# model rejects a dataset from another organization, and the composite
# foreign key enforces the same rule at the database level, so a report
# referencing another org's dataset cannot exist even through a write that
# bypasses the validations (R-01 AC 4).
#
# The query_definition is validated against the Q-01 engine metadata on
# every save (R-01 AC 2): the dataset must be the report's own, every
# referenced field a known dimension or active metric, operators only from
# the §11.3 allowlist, sizes bounded. A definition that was valid at save
# time can still fail at run time when the dataset changes — the run
# endpoint re-validates before executing.
class Report < ApplicationRecord
  # The MVP visualization set (plan §12.1/§12.2): table and KPI land with
  # R-03, bar/line/pie/donut/area with R-04; the allowlist exists from the
  # start so no arbitrary string can reach the rendering layer.
  VISUALIZATION_TYPES = %w[table kpi bar line pie donut area].freeze
  STATUSES = %w[active archived].freeze

  belongs_to :organization
  belongs_to :dataset
  belongs_to :created_by, class_name: "User", optional: true
  belongs_to :updated_by, class_name: "User", optional: true
  # The execution audit trail survives a deleted report (the rows keep
  # their dataset attribution and lose only the report reference).
  has_many :query_executions, dependent: :nullify

  # Plain inclusion validation instead of an enum: the "table" value would
  # collide with ActiveRecord::Relation's own method names, and no scope on
  # the visualization type is needed.
  validates :visualization_type, inclusion: { in: VISUALIZATION_TYPES }
  enum :status, STATUSES.index_by(&:itself), validate: true, default: "active"

  validates :name, presence: true
  validate :validate_dataset_organization
  validate :validate_query_definition

  before_validation do
    self.query_definition = {} if query_definition.nil?
    self.query_definition = query_definition.stringify_keys if query_definition.is_a?(Hash)
    self.visualization_options = {} if visualization_options.nil?
    self.visualization_options = visualization_options.stringify_keys if visualization_options.is_a?(Hash)
  end

  # §12.3 — pin the dataset version the report is built against: on create
  # and whenever the definition or the dataset changes; unrelated updates
  # keep the original pin.
  before_validation :pin_dataset_version,
                    if: -> { dataset && (dataset_version.nil? || dataset_id_changed? || query_definition_changed?) }

  # The form's JSON textarea content: empty for a pristine report, pretty
  # JSON once a definition exists.
  def query_definition_json_for_form
    query_definition.blank? ? "" : JSON.pretty_generate(query_definition)
  end

  private

    def pin_dataset_version
      self.dataset_version = dataset.current_version
    end

    def validate_dataset_organization
      return if dataset.nil? || organization_id.nil? || dataset.organization_id == organization_id

      errors.add(:dataset, "belongs to another organization")
    end

    def validate_query_definition
      unless query_definition.is_a?(Hash)
        return errors.add(:query_definition, "must be an object")
      end
      return if query_definition.empty?

      slug = query_definition["dataset"]
      if slug.blank?
        errors.add(:query_definition, "must name its dataset")
        return
      end
      if dataset && slug != dataset.slug
        errors.add(:query_definition, "must target dataset \"#{dataset.slug}\"")
        return
      end
      return if organization.nil? || dataset.nil?

      validation = QueryEngine::Validator.validate(query_definition, organization: organization)
      validation.errors.each { |issue| errors.add(:query_definition, issue.message) }
    end
end
