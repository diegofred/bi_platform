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
  # The MVP visualization set (plan §12.1/§12.2): table and KPI landed with
  # R-03; bar/line/pie/donut/area with R-04. The allowlist exists from the
  # start so no arbitrary string can reach the rendering layer.
  VISUALIZATION_TYPES = %w[table kpi bar line pie donut area].freeze
  STATUSES = %w[active archived].freeze

  # R-04 AC 3 — the per-type visualization option allowlist: keys outside
  # the type's set are invalid combinations and are rejected at save (the
  # same set ChartDataBuilder reads; axis titles exist only for the
  # cartesian types, format/decimals only for the KPI).
  VISUALIZATION_OPTIONS = {
    "table" => %w[title],
    "kpi" => %w[title format decimals],
    "bar" => %w[title legend x_axis_title y_axis_title],
    "line" => %w[title legend x_axis_title y_axis_title],
    "area" => %w[title legend x_axis_title y_axis_title],
    "pie" => %w[title legend],
    "donut" => %w[title legend]
  }.freeze

  belongs_to :organization
  belongs_to :dataset
  belongs_to :created_by, class_name: "User", optional: true
  belongs_to :updated_by, class_name: "User", optional: true
  # The execution audit trail survives a deleted report (the rows keep
  # their dataset attribution and lose only the report reference).
  has_many :query_executions, dependent: :nullify
  # R-05 AC 4 (plan §19.2 case 13) — a dashboard widget survives a deleted
  # report with a nullified reference and renders a defined placeholder
  # instead of the dashboard erroring or losing the widget.
  has_many :dashboard_widgets, dependent: :nullify

  # Plain inclusion validation instead of an enum: the "table" value would
  # collide with ActiveRecord::Relation's own method names, and no scope on
  # the visualization type is needed.
  validates :visualization_type, inclusion: { in: VISUALIZATION_TYPES }
  enum :status, STATUSES.index_by(&:itself), validate: true, default: "active"

  validates :name, presence: true
  validate :validate_dataset_organization
  validate :validate_query_definition
  validate :validate_visualization_options

  before_validation do
    self.query_definition = {} if query_definition.nil?
    self.query_definition = query_definition.stringify_keys if query_definition.is_a?(Hash)
    self.visualization_options = {} if visualization_options.nil?
    self.visualization_options = visualization_options.stringify_keys if visualization_options.is_a?(Hash)
    normalize_visualization_options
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

    # R-04 — form values arrive as strings; the stored options are typed
    # (legend boolean, decimals integer, titles trimmed). Blank values are
    # dropped so an untouched form field never persists an empty option;
    # values that cannot be normalized stay for the validation to reject.
    def normalize_visualization_options
      return unless visualization_options.is_a?(Hash)

      self.visualization_options = visualization_options.filter_map do |key, value|
        value = normalize_option_value(key, value)
        [ key, value ] unless value.nil?
      end.to_h
    end

    def normalize_option_value(key, value)
      return normalize_legend(value) if key == "legend"
      return normalize_decimals(value) if key == "decimals"

      value.is_a?(String) ? value.strip.presence : value
    end

    def normalize_legend(value)
      return true if value.in?([ true, "true", "1" ])
      return false if value.in?([ false, "false", "0" ])

      value
    end

    def normalize_decimals(value)
      return value unless value.is_a?(String) && value.match?(/\A\d+\z/)

      Integer(value, 10)
    end

    # R-04 AC 3 — invalid option combinations are rejected at save: keys
    # outside the visualization type's allowlist, wrong value shapes, or
    # axis titles on non-cartesian types.
    def validate_visualization_options
      unless visualization_options.is_a?(Hash)
        return errors.add(:visualization_options, "must be an object")
      end

      allowed = VISUALIZATION_OPTIONS[visualization_type]
      return if allowed.nil?

      visualization_options.each_key do |key|
        next if key.in?(allowed)

        errors.add(:visualization_options, "unknown option \"#{key}\" for #{visualization_type} reports")
      end
      validate_option_titles
      validate_option_legend
      # format/decimals are KPI-only options; a foreign type already gets
      # the unknown-key error above, so the value checks run only there.
      validate_option_format if "format".in?(allowed) && visualization_options.key?("format")
      validate_option_decimals if "decimals".in?(allowed) && visualization_options.key?("decimals")
    end

    def validate_option_titles
      { "title" => Visualization::ChartDataBuilder::MAX_TITLE_LENGTH,
        "x_axis_title" => Visualization::ChartDataBuilder::MAX_AXIS_TITLE_LENGTH,
        "y_axis_title" => Visualization::ChartDataBuilder::MAX_AXIS_TITLE_LENGTH }.each do |key, maximum|
        value = visualization_options[key]
        next if value.nil?
        unless value.is_a?(String)
          errors.add(:visualization_options, "#{key.tr('_', ' ')} must be text")
          next
        end
        if value.length > maximum
          errors.add(:visualization_options, "#{key.tr('_', ' ')} is too long (maximum is #{maximum} characters)")
        end
      end
    end

    def validate_option_legend
      value = visualization_options["legend"]
      return if value.nil? || value.equal?(true) || value.equal?(false)

      errors.add(:visualization_options, "legend must be true or false")
    end

    def validate_option_format
      value = visualization_options["format"]
      return if value.in?(Visualization::ChartDataBuilder::FORMATS)

      errors.add(:visualization_options,
                 "format must be one of: #{Visualization::ChartDataBuilder::FORMATS.join(", ")}")
    end

    def validate_option_decimals
      value = visualization_options["decimals"]
      maximum = Visualization::ChartDataBuilder::MAX_DECIMALS
      return if value.is_a?(Integer) && value.between?(0, maximum)

      errors.add(:visualization_options, "decimals must be an integer between 0 and #{maximum}")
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
