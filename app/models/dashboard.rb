# R-05 — A dashboard (plan §7.4 dashboards, §13): the composition surface
# that arranges existing reports as widgets. The layout JSONB follows the
# §13.2 shape ({ columns, widgets: [{ id, x, y, width, height }] }) and is
# validated server-side on every save; the widget identity inside it is a
# real DashboardWidget record id, never an arbitrary client-chosen id
# (§13.2: "no confiar en IDs arbitrarios para autorizar recursos").
#
# Tenant rule (plan §6.3): the dashboard's organization is never taken from
# client input — the controller builds it inside Current.organization.
class Dashboard < ApplicationRecord
  # MVP visibility values: "members" (every member of the organization can
  # view — the §28 Viewer flow) and "private" (managers only). The
  # allowlist exists from the start so no arbitrary string reaches the
  # rendering layer; the read-mode policy application lands with R-06.
  VISIBILITIES = %w[members private].freeze

  # The §13.2 grid: 12 columns by default, bounded so a layout can never
  # demand an unbounded canvas.
  DEFAULT_COLUMNS = 12
  MAX_COLUMNS = 24
  MAX_LAYOUT_WIDGETS = 100

  # R-07 — global dashboard filters (plan §13.3). The stored
  # filters_configuration declares filters, never values:
  # {"filters" => [{"id", "label", "data_type", "operator",
  #                 "mappings" => { widget_id => dimension_name }}]}.
  # The mapping is the §13.3 explicit contract between the filter field
  # and each widget's dataset — two same-named fields in different
  # datasets are never assumed to be the same dimension, so only an
  # explicitly mapped widget is affected. Values arrive per request and
  # are re-validated by the Q-01 engine when the merged definition runs.
  MAX_FILTERS = 10
  MAX_FILTER_MAPPINGS = 100
  MAX_FILTER_LABEL_LENGTH = 100
  FILTER_ID_RE = /\A[A-Za-z0-9_-]{1,64}\z/
  # The §11.3 operators a global filter may declare. between/in stay
  # report-definition operators (their array values have no single-input
  # global filter UI in the MVP); a dashboard filter is limited to scalar
  # and null operators, all of which the engine's filter path already
  # implements (Q-03).
  GLOBAL_FILTER_OPERATORS = %w[equals not_equals contains greater_than
                               greater_than_or_equal less_than
                               less_than_or_equal is_null is_not_null].freeze
  NULL_VALUE_OPERATORS = %w[is_null is_not_null].freeze

  belongs_to :organization
  belongs_to :created_by, class_name: "User", optional: true
  belongs_to :updated_by, class_name: "User", optional: true
  has_many :dashboard_widgets, dependent: :destroy, inverse_of: :dashboard

  accepts_nested_attributes_for :dashboard_widgets, allow_destroy: true,
                                                    reject_if: ->(attrs) { attrs["report_id"].blank? }

  # Plain inclusion validation instead of an enum: the "private" value
  # would collide with ActiveRecord::Relation's own method names, and no
  # scope on the visibility is needed.
  validates :visibility, inclusion: { in: VISIBILITIES }

  validates :name, presence: true
  validate :validate_layout
  validate :validate_filters_configuration

  before_validation do
    self.layout = {} if layout.nil?
    self.layout = layout.stringify_keys if layout.is_a?(Hash)
    self.filters_configuration = {} if filters_configuration.nil?
    self.filters_configuration = filters_configuration.stringify_keys if filters_configuration.is_a?(Hash)
  end

  # R-05 AC 3 — a full copy: name suffixed "(copy)", layout, filters,
  # visibility and every widget row carried over, with the layout's widget
  # ids and the filters' widget mappings remapped to the copies' real
  # record ids (the §13.2 identity rule survives duplication). Returns the
  # saved copy; nothing persists on failure.
  def duplicate(created_by: nil)
    copy = dup
    copy.name = "#{name} (copy)"
    copy.created_by = created_by
    copy.updated_by = created_by
    copy.layout = {}
    # The filters' mappings are keyed by this dashboard's widget ids, which
    # do not exist on the copy until its widgets are created below; saving
    # the copied declarations first would fail the mapping validation.
    copy.filters_configuration = {}

    transaction do
      copy.save!
      id_map = {}
      dashboard_widgets.order(:position).each do |widget|
        twin = widget.dup
        twin.dashboard = copy
        twin.save!
        id_map[widget.id] = twin.id
      end
      copy.update!(layout: remapped_layout(id_map),
                   filters_configuration: remapped_filters(id_map))
    end

    copy
  end

  # R-06 — derives the §13.2 layout from the widget rows: position order,
  # each widget row-packed into the first free slot of the grid (width
  # and height from the widget record). Row-packing cannot produce
  # overlaps, so a derived layout passes the layout validation whenever
  # every width fits the grid; a width beyond the column count is left to
  # that validation to reject with its stable message. The builder (R-06)
  # calls this after the widgets are persisted, because the §13.2
  # identity rule requires real widget record ids.
  def layout_from_widgets
    columns = layout.is_a?(Hash) && layout["columns"].is_a?(Integer) ? layout["columns"] : DEFAULT_COLUMNS
    placed = []
    entries = dashboard_widgets.order(:position, :id).map do |widget|
      x, y = next_free_slot(placed, widget.width, widget.height, columns)
      entry = { "id" => widget.id, "x" => x, "y" => y, "width" => widget.width, "height" => widget.height }
      placed << entry
      entry
    end
    { "columns" => columns, "widgets" => entries }
  end

  # R-07 — the normalized filter declarations, with mappings keyed by the
  # real widget record id (JSONB keys are strings). Only structurally
  # recognizable entries are returned; the save-time validation is the
  # gate, and a declaration that no longer resolves (a dataset changed
  # after the save) simply maps to nothing at read time.
  def filter_definitions
    filters = filters_configuration.is_a?(Hash) ? filters_configuration["filters"] : nil
    return [] unless filters.is_a?(Array)

    filters.filter_map do |filter|
      next unless filter.is_a?(Hash) && filter["id"].is_a?(String)

      mappings = filter["mappings"].is_a?(Hash) ? filter["mappings"] : {}
      mappings = mappings.select { |key, value| key.match?(/\A\d+\z/) && value.is_a?(String) && value.present? }
                         .transform_keys(&:to_i)
      { id: filter["id"], label: filter["label"].to_s, data_type: filter["data_type"].to_s,
        operator: filter["operator"].to_s, mappings: mappings }
    end
  end

  # R-07 — resolves the request's submitted filter values against the
  # stored declarations. Each submitted value is coerced to the filter's
  # declared type; a value that cannot be coerced is reported as an error
  # and that filter is not applied (its widgets render unfiltered by it).
  # A filter id that was never declared is ignored, and a blank value
  # means "not applied" (clearing the input clears the filter). Null
  # operators apply whenever their input is present and carry no value.
  # The coerced values are validated again by the Q-01 engine when the
  # merged definition runs — the values are data, never code.
  def applied_filters(submitted_values = {})
    submitted = submitted_values.is_a?(Hash) ? submitted_values : {}
    submitted = submitted.transform_values { |value| value.respond_to?(:to_s) ? value.to_s : "" }

    filter_definitions.map do |filter|
      entry = filter.merge(applied: false, value: nil, raw: nil, error: nil)
      next entry unless submitted.key?(filter[:id])

      raw = submitted[filter[:id]]
      entry[:raw] = raw
      if NULL_VALUE_OPERATORS.include?(filter[:operator])
        entry[:applied] = true
        next entry
      end
      next entry if raw.blank?

      coerced = coerce_filter_value(filter[:data_type], raw)
      if coerced == :invalid
        entry[:error] = "expects #{coercion_expectation(filter[:data_type])}"
      else
        entry[:applied] = true
        entry[:value] = coerced
      end
      entry
    end
  end

  # R-07 — the widget's effective query definition: the stored definition
  # of its report plus one filter per applied global filter explicitly
  # mapped to this widget (plan §13.3: no name-matching — an unmapped
  # widget is unaffected). Returns nil when no filter applies, so the
  # caller runs the report's own definition unchanged. The merged
  # definition goes through the Q-01 validator and the Q-03 filter
  # builder like any other definition.
  def effective_definition_for(widget, applied)
    applicable = applied.select { |entry| entry[:applied] && entry[:mappings][widget.id].present? }
    return nil if applicable.empty?

    base = widget.report&.query_definition
    return nil unless base.is_a?(Hash)

    merged = base.deep_dup
    merged["filters"] = Array(merged["filters"]) + applicable.map do |entry|
      filter = { "field" => entry[:mappings][widget.id], "operator" => entry[:operator] }
      filter["value"] = entry[:value] unless NULL_VALUE_OPERATORS.include?(entry[:operator])
      filter
    end
    merged
  end

  # R-07 — the builder's add-filter round trip: the next free filter id.
  def next_filter_id
    existing = filter_definitions.index_by { |filter| filter[:id] }
    suffix = existing.size + 1
    candidate = "filter_#{suffix}"
    candidate = "filter_#{suffix += 1}" while existing.key?(candidate)
    candidate
  end

  private

    # R-05 AC 1 — the layout contract: schema shape, coords within the
    # column count, positive sizes, no overlapping widgets, and every
    # widget id a real widget of this dashboard. Invalid layouts are
    # rejected with stable messages (the same text every time, so the UI
    # and API can rely on them).
    def validate_layout
      unless layout.is_a?(Hash)
        return errors.add(:layout, "must be an object")
      end
      return if layout.empty?

      columns = validate_columns
      entries = validate_widget_entries
      return if errors.any? || columns.nil?

      validate_bounds(entries, columns)
      validate_no_overlap(entries) if errors.empty?
    end

    def validate_columns
      value = layout["columns"].nil? ? DEFAULT_COLUMNS : layout["columns"]
      unless value.is_a?(Integer) && value.between?(1, MAX_COLUMNS)
        errors.add(:layout, "columns must be an integer between 1 and #{MAX_COLUMNS}")
        return nil
      end

      value
    end

    def validate_widget_entries
      widgets = layout["widgets"]
      unless widgets.is_a?(Array)
        errors.add(:layout, "widgets must be an array")
        return []
      end
      if widgets.size > MAX_LAYOUT_WIDGETS
        errors.add(:layout, "must not contain more than #{MAX_LAYOUT_WIDGETS} widgets")
        return []
      end

      widgets.filter_map do |entry|
        validate_widget_entry(entry)
      end
    end

    def validate_widget_entry(entry)
      unless entry.is_a?(Hash)
        errors.add(:layout, "each widget must be an object")
        return nil
      end

      id = entry["id"]
      coords = %w[x y width height].map { |key| entry[key] }
      unless id.is_a?(Integer) && coords.all?(Integer)
        errors.add(:layout, "each widget must carry integer id, x, y, width and height")
        return nil
      end
      unless dashboard_widgets.exists?(id)
        errors.add(:layout, "widget #{id} is not a widget of this dashboard")
        return nil
      end

      entry
    end

    def validate_bounds(entries, columns)
      entries.each do |entry|
        x, y, width, height = entry.values_at("x", "y", "width", "height")
        errors.add(:layout, "widget #{entry['id']} must start at x >= 0 and y >= 0") if x.negative? || y.negative?
        errors.add(:layout, "widget #{entry['id']} must have positive width and height") if width <= 0 || height <= 0
        if x + width > columns
          errors.add(:layout, "widget #{entry['id']} exceeds the #{columns}-column grid")
        end
      end
    end

    # Two placed widgets overlap when both their column ranges and their
    # row ranges intersect (half-open intervals, so edge-touching is fine).
    def validate_no_overlap(entries)
      entries.combination(2).each do |first, second|
        next unless overlap?(first, second)

        errors.add(:layout, "widgets #{first['id']} and #{second['id']} overlap")
      end
    end

    def overlap?(first, second)
      first_x, first_w = first.values_at("x", "width")
      second_x, second_w = second.values_at("x", "width")
      first_y, first_h = first.values_at("y", "height")
      second_y, second_h = second.values_at("y", "height")

      first_x < second_x + second_w && second_x < first_x + first_w &&
        first_y < second_y + second_h && second_y < first_y + first_h
    end

    def next_free_slot(placed, width, height, columns)
      # A width wider than the grid has no free slot anywhere; park it
      # below everything so the layout validation rejects it with its
      # stable message instead of this scan looping forever.
      return [ 0, placed.map { |entry| entry["y"] + entry["height"] }.max || 0 ] if width > columns

      y = 0
      loop do
        (0..(columns - width)).each do |x|
          candidate = { "x" => x, "y" => y, "width" => width, "height" => height }
          return [ x, y ] unless placed.any? { |entry| overlap?(candidate, entry) }
        end
        y += 1
      end
    end

    def remapped_layout(id_map)
      remapped = layout.deep_dup
      remapped["widgets"] = Array(remapped["widgets"]).map do |entry|
        entry = entry.dup
        entry["id"] = id_map.fetch(entry["id"])
        entry
      end
      remapped
    end

    # R-05 AC 3 — the copied filters' §13.3 mappings are keyed by the
    # original widget record ids; remap them to the copies' real ids so the
    # copy's save-time validation resolves every mapping against its own
    # widgets.
    def remapped_filters(id_map)
      remapped = filters_configuration.deep_dup
      Array(remapped["filters"]).each do |filter|
        next unless filter.is_a?(Hash) && filter["mappings"].is_a?(Hash)

        filter["mappings"] = filter["mappings"].transform_keys do |key|
          id_map.fetch(key.to_i).to_s
        end
      end
      remapped
    end

    # R-07 AC 3 — the §13.3 filter contract, validated on every save with
    # stable messages: shape, ids, labels, the declared type and operator,
    # and every mapping pointing at a real widget of this dashboard and a
    # filterable dimension of that widget's dataset whose type matches the
    # filter's (a metric or a same-named field of another dataset is never
    # accepted — the mapping is explicit, never inferred by name).
    def validate_filters_configuration
      unless filters_configuration.is_a?(Hash)
        return errors.add(:filters_configuration, "must be an object")
      end

      filters = filters_configuration["filters"]
      return if filters.nil?
      unless filters.is_a?(Array)
        return errors.add(:filters_configuration, "filters must be an array")
      end
      if filters.size > MAX_FILTERS
        errors.add(:filters_configuration, "must not declare more than #{MAX_FILTERS} filters")
      end

      declared_ids = []
      filters.each do |filter|
        messages = validate_filter_entry(filter)
        messages.each { |message| errors.add(:filters_configuration, message) }
        declared_ids << filter["id"] if filter.is_a?(Hash) && filter["id"].is_a?(String)
      end

      declared_ids.tally.each_key do |id|
        next unless declared_ids.count(id) > 1

        errors.add(:filters_configuration, "filter id \"#{id}\" is declared more than once")
      end
    end

    def validate_filter_entry(filter)
      return [ "each filter must be an object" ] unless filter.is_a?(Hash)
      return [ "each filter carries unknown keys" ] unless (filter.keys - %w[id label data_type operator mappings]).empty?

      messages = []
      id = filter["id"]
      if id.is_a?(String) && id.match?(FILTER_ID_RE)
        prefix = "filter \"#{id}\""
      else
        messages << "filter id must be 1-64 letters, digits, hyphens or underscores"
        prefix = "filter"
      end

      label = filter["label"]
      unless label.is_a?(String) && label.present? && label.length <= MAX_FILTER_LABEL_LENGTH
        messages << "#{prefix} must carry a label of at most #{MAX_FILTER_LABEL_LENGTH} characters"
      end
      unless filter["data_type"].in?(Dimension::DATA_TYPES)
        messages << "#{prefix} must declare a data type among: #{Dimension::DATA_TYPES.join(', ')}"
      end
      unless filter["operator"].in?(GLOBAL_FILTER_OPERATORS)
        messages << "#{prefix} must use one of the operators: #{GLOBAL_FILTER_OPERATORS.join(', ')}"
      end

      messages.push(*validate_filter_mappings(filter, prefix))
      messages
    end

    def validate_filter_mappings(filter, prefix)
      mappings = filter["mappings"]
      return [ "#{prefix} must carry a mappings object" ] unless mappings.is_a?(Hash)
      return [ "#{prefix} must not map more than #{MAX_FILTER_MAPPINGS} widgets" ] if mappings.size > MAX_FILTER_MAPPINGS

      messages = []
      mappings.each do |widget_key, dimension_name|
        unless widget_key.match?(/\A\d+\z/) && dashboard_widgets.exists?(widget_key.to_i)
          messages << "#{prefix} maps an unknown widget (#{widget_key.inspect})"
          next
        end
        unless dimension_name.is_a?(String) && dimension_name.present?
          messages << "#{prefix} maps widget #{widget_key} to an empty dimension"
          next
        end

        dimension = dashboard_widgets.find_by(id: widget_key.to_i)&.report&.dataset&.dimensions&.find_by(name: dimension_name)
        if dimension.nil?
          messages << "#{prefix} maps widget #{widget_key} to \"#{dimension_name}\", " \
                      "which is not a dimension of that widget's dataset"
        elsif !dimension.filterable?
          messages << "#{prefix} maps widget #{widget_key} to \"#{dimension_name}\", " \
                      "which cannot be used for filtering"
        elsif filter["data_type"].in?(Dimension::DATA_TYPES) && dimension.data_type != filter["data_type"]
          messages << "#{prefix} maps widget #{widget_key} to \"#{dimension_name}\" (#{dimension.data_type}), " \
                      "which is incompatible with the filter's #{filter['data_type']} type"
        end
      end
      messages
    end

    # R-07 — request values arrive as strings; the declared type decides
    # the coercion. Strings (and date/datetime strings) pass through — the
    # Q-01 engine binds them as parameters, never code.
    def coerce_filter_value(data_type, raw)
      case data_type
      when "number"
        begin
          Integer(raw, 10)
        rescue ArgumentError, TypeError
          begin
            Float(raw)
          rescue ArgumentError, TypeError
            :invalid
          end
        end
      when "boolean"
        case raw.downcase
        when "true" then true
        when "false" then false
        else :invalid
        end
      else
        raw
      end
    end

    def coercion_expectation(data_type)
      case data_type
      when "number" then "a number"
      when "boolean" then "true or false"
      else "a value"
      end
    end
end
