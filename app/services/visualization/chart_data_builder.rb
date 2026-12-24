module Visualization
  # R-03 — translates a normalized Query Engine result (the Q-04
  # ResultFormatter shape: columns with name/type, rows of JSON-safe values)
  # into the option JSON the chart layer renders (plan §12.1 step 7: titles,
  # formats). The translation is decoupled from SQL: the builder sees only
  # the normalized result, never the query, and the Stimulus
  # chart_controller receives this JSON and renders it — no result-to-chart
  # logic lives in JavaScript (R-03 AC 3).
  #
  # Table and KPI/single value land with R-03; bar/line/pie/donut/area are
  # the R-04 additions over the same seam (§12.2 — the only ECharts types
  # in the MVP). Chart payloads carry a ready-made ECharts option object
  # under the "echarts" key, which the controller hands to
  # echarts.setOption as-is. The translation rules are deterministic and
  # documented here:
  #   - the category axis / slice names come from the first non-numeric
  #     column (the first column when every column is numeric);
  #   - bar/line/area draw one series per numeric column, named after it;
  #   - pie/donut draw one slice per row from the first numeric column;
  #   - a result without rows, or without a numeric column to plot, carries
  #     no "echarts" key and the report view keeps its server-rendered
  #     fallback (empty state / plain table) instead of a broken chart.
  #
  # Formats (§12.1 step 7): the KPI value is formatted server-side from the
  # report's visualization_options ("format" + "decimals"); when no format
  # is configured, the selected metric's own stored format is honored when
  # it is one of the recognized values. Unknown formats degrade to plain
  # rendering instead of failing a report render.
  class ChartDataBuilder
    UnsupportedTypeError = Class.new(StandardError)

    SUPPORTED_TYPES = %w[table kpi bar line pie donut area].freeze

    # The recognized §12.1 formats. "number" renders thousands-delimited
    # with optional decimals, "percent" multiplies by 100 and appends %,
    # "date"/"datetime" render the ISO 8601 value's date/date-time part.
    FORMATS = %w[plain number percent date datetime].freeze
    NUMERIC_TYPES = %w[integer number].freeze
    MAX_DECIMALS = 6
    MAX_TITLE_LENGTH = 200
    MAX_AXIS_TITLE_LENGTH = 100
    PIE_RADIUS = "70%"
    DONUT_RADIUS = [ "45%", "70%" ].freeze

    class << self
      def supported?(visualization_type)
        visualization_type.to_s.in?(SUPPORTED_TYPES)
      end

      # `metric_formats` maps metric name → stored format string (the
      # per-metric format of §12.1 step 7); used as the KPI fallback when
      # the report options carry no format.
      def build(visualization_type:, result:, visualization_options: {}, metric_formats: {})
        unless supported?(visualization_type)
          raise UnsupportedTypeError, "unsupported visualization type: #{visualization_type.inspect}"
        end

        options = visualization_options.is_a?(Hash) ? visualization_options.stringify_keys : {}
        formats = metric_formats.is_a?(Hash) ? metric_formats.stringify_keys : {}
        builder = new(options, formats)
        case visualization_type
        when "table" then builder.table(result)
        when "kpi" then builder.kpi(result)
        when "bar" then builder.cartesian(result, "bar")
        when "line" then builder.cartesian(result, "line")
        when "area" then builder.cartesian(result, "area")
        when "pie" then builder.pie(result, "pie")
        when "donut" then builder.pie(result, "donut")
        end
      end
    end

    def initialize(options, metric_formats)
      @title = clean_title(options["title"])
      @decimals = parse_decimals(options["decimals"])
      @requested_format = normalized_format(options["format"])
      @metric_formats = metric_formats
      @x_axis_title = clean_axis_title(options["x_axis_title"])
      @y_axis_title = clean_axis_title(options["y_axis_title"])
      @legend_shown = options["legend"] != false
    end

    # The table option carries the normalized columns and rows as-is (the
    # values are already JSON-safe query output); the client renders them
    # without any reshaping.
    def table(result)
      {
        "type" => "table",
        "title" => @title,
        "columns" => result.columns.map do |column|
          { "name" => column_value(column, :name).to_s, "type" => column_value(column, :type).to_s }
        end,
        "rows" => result.rows,
        "empty" => result.rows.empty?
      }
    end

    # The KPI option carries the already-formatted display string: the
    # formatting rules are server-side decisions (§12.1 step 7), not client
    # logic. The value is the first row's first numeric cell; a KPI over a
    # result without numbers falls back to the first cell.
    def kpi(result)
      row = result.rows.first
      column_index = kpi_column_index(result.columns, row)
      value = row && column_index && row[column_index]
      column = column_index && result.columns[column_index]

      {
        "type" => "kpi",
        "title" => @title,
        "value" => value,
        "formatted_value" => value.nil? ? nil : format_value(value, column),
        "empty" => value.nil?
      }
    end

    # R-04 — bar/line/area: one ECharts series per numeric column over a
    # category axis built from the first non-numeric column. Area is a line
    # series with an areaStyle fill (ECharts has no separate "area" series
    # type). The payload omits the "echarts" key when nothing is plottable
    # (no numeric column), so the view keeps its fallback.
    def cartesian(result, type)
      chart_payload(result, type) do |category_index, numeric_indexes|
        next nil if numeric_indexes.empty?

        series = numeric_indexes.map do |index|
          series = { "name" => column_name(result.columns[index]),
                     "type" => type == "bar" ? "bar" : "line",
                     "data" => result.rows.map { |row| row[index] } }
          series["areaStyle"] = {} if type == "area"
          series
        end

        {
          "xAxis" => axis("category", @x_axis_title).merge("data" => result.rows.map { |row| row[category_index] }),
          "yAxis" => axis("value", @y_axis_title),
          "series" => series,
          "legend" => legend_option,
          "tooltip" => { "trigger" => "axis" }
        }
      end
    end

    # R-04 — pie/donut: one slice per row, named after the category column
    # and valued from the first numeric column; the donut is the same pie
    # with an inner radius.
    def pie(result, type)
      chart_payload(result, type) do |category_index, numeric_indexes|
        next nil if numeric_indexes.empty?

        value_index = numeric_indexes.first
        data = result.rows.map do |row|
          { "name" => row[category_index].to_s, "value" => row[value_index] }
        end

        {
          "series" => [ {
            "type" => "pie",
            "radius" => type == "donut" ? DONUT_RADIUS : PIE_RADIUS,
            "data" => data
          } ],
          "legend" => legend_option,
          "tooltip" => { "trigger" => "item" }
        }
      end
    end

    private

    # The shared chart-payload shape: the wrapper carries the type, title
    # and empty flag; the yielded block builds the ECharts option object
    # (nil when nothing is plottable, in which case the key is omitted).
    def chart_payload(result, type)
      payload = { "type" => type, "title" => @title, "empty" => result.rows.empty? }
      return payload if result.rows.empty?

      echarts = yield category_column_index(result), numeric_column_indexes(result)
      payload["echarts"] = echarts if echarts
      payload
    end

    def axis(kind, title)
      axis = { "type" => kind }
      axis["name"] = title if title
      axis
    end

    def legend_option
      { "show" => @legend_shown }
    end

    def clean_axis_title(title)
      title.is_a?(String) ? title.first(MAX_AXIS_TITLE_LENGTH) : nil
    end

    def column_name(column)
      column_value(column, :name).to_s
    end

    def category_column_index(result)
      index = result.columns.index { |column| !column_value(column, :type).to_s.in?(NUMERIC_TYPES) }
      index || 0
    end

    def numeric_column_indexes(result)
      result.columns.each_with_index
            .select { |column, _| column_value(column, :type).to_s.in?(NUMERIC_TYPES) }
            .map(&:last)
    end

    def clean_title(title)
      title.is_a?(String) ? title.first(MAX_TITLE_LENGTH) : nil
    end

    def parse_decimals(raw)
      return nil if raw.blank?

      decimals = raw.is_a?(String) ? Integer(raw, 10) : Integer(raw)
      decimals.clamp(0, MAX_DECIMALS)
    rescue ArgumentError, TypeError
      nil
    end

    def normalized_format(raw)
      format = raw.to_s
      format.in?(FORMATS) ? format : "plain"
    end

    # ResultFormatter emits symbol-keyed columns; the cache round-trip
    # (Q-05) restores string keys. Both shapes are accepted so the chart
    # layer renders identically for fresh and cached results.
    def column_value(column, key)
      column[key] || column[key.to_s]
    end

    def kpi_column_index(columns, row)
      return nil if row.nil?

      numeric = columns.each_with_index.find do |column, index|
        column_value(column, :type).to_s.in?(NUMERIC_TYPES) && row[index].is_a?(Numeric)
      end
      numeric ? numeric.last : (row.index { |value| !value.nil? } || 0)
    end

    def effective_format(column)
      return @requested_format unless @requested_format == "plain"

      metric_format = column && @metric_formats[column_value(column, :name).to_s]
      metric_format.to_s.in?(FORMATS) ? metric_format : "plain"
    end

    def format_value(value, column)
      case effective_format(column)
      when "number" then format_number(value)
      when "percent" then format_percent(value)
      when "date" then format_date(value)
      when "datetime" then value.to_s
      else value.to_s
      end
    end

    def format_number(value)
      return value.to_s unless value.is_a?(Numeric)

      if @decimals
        # An explicitly configured precision is kept digit-for-digit
        # ("1,234.50"), not stripped.
        ActiveSupport::NumberHelper.number_to_delimited(
          ActiveSupport::NumberHelper.number_to_rounded(value, precision: @decimals)
        )
      elsif value.is_a?(Float)
        ActiveSupport::NumberHelper.number_to_delimited(value.to_s)
      else
        ActiveSupport::NumberHelper.number_to_delimited(value)
      end
    end

    def format_percent(value)
      return value.to_s unless value.is_a?(Numeric)

      percent = ActiveSupport::NumberHelper.number_to_rounded(
        value * 100, precision: @decimals || 1, strip_insignificant_zeros: @decimals.nil?
      )
      "#{ActiveSupport::NumberHelper.number_to_delimited(percent)}%"
    end

    # The formatter (Q-04) delivers dates as "YYYY-MM-DD" and datetimes as
    # ISO 8601; the "date" format renders the date part of either.
    def format_date(value)
      string = value.to_s
      string.match?(/\A\d{4}-\d{2}-\d{2}/) ? string.first(10) : string
    end
  end
end
