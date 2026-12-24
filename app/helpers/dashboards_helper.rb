module DashboardsHelper
  # R-06 — the read mode positions a widget by its stored §13.2 layout
  # entry (1-based CSS grid lines over the 0-based layout coordinates);
  # a widget without an entry flows in position order, spanning its own
  # width. Values come from the server-validated layout, never client
  # input.
  def widget_grid_style(entry, widget)
    if entry
      "grid-column:#{entry["x"] + 1} / span #{entry["width"]};" \
        "grid-row:#{entry["y"] + 1} / span #{entry["height"]};"
    else
      "grid-column:span #{widget.width};"
    end
  end

  # R-07 — the builder's mapping options for one widget: every filterable
  # dimension of the widget's report's dataset, labeled with its declared
  # type so a type-incompatible pick is visible before the save-time
  # validation rejects it. A widget without an available report offers no
  # mappings (its dataset is unknown).
  def widget_dimension_options(widget)
    return [] unless widget.report_available? && widget.report.dataset

    widget.report.dataset.dimensions.where(filterable: true).order(:name)
          .map { |dimension| [ "#{dimension.name} (#{dimension.data_type})", dimension.name ] }
  end
end
