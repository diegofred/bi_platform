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

  before_validation do
    self.layout = {} if layout.nil?
    self.layout = layout.stringify_keys if layout.is_a?(Hash)
    self.filters_configuration = {} if filters_configuration.nil?
    self.filters_configuration = filters_configuration.stringify_keys if filters_configuration.is_a?(Hash)
  end

  # R-05 AC 3 — a full copy: name suffixed "(copy)", layout, filters,
  # visibility and every widget row carried over, with the layout's widget
  # ids remapped to the copies' real record ids (the §13.2 identity rule
  # survives duplication). Returns the saved copy; nothing persists on
  # failure.
  def duplicate(created_by: nil)
    copy = dup
    copy.name = "#{name} (copy)"
    copy.created_by = created_by
    copy.updated_by = created_by
    copy.layout = {}
    copy.filters_configuration = filters_configuration.deep_dup
    copy.layout = {} if copy.layout.nil?

    transaction do
      copy.save!
      id_map = {}
      dashboard_widgets.order(:position).each do |widget|
        twin = widget.dup
        twin.dashboard = copy
        twin.save!
        id_map[widget.id] = twin.id
      end
      copy.update!(layout: remapped_layout(id_map))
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
end
