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
end
