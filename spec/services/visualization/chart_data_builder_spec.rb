require "rails_helper"

RSpec.describe Visualization::ChartDataBuilder do
  # A normalized Q-04 result (ResultFormatter shape): symbol-keyed columns
  # for a fresh execution, string-keyed after the Q-05 cache round-trip.
  def result(columns, rows)
    QueryEngine::Executor::Result.new(
      columns: columns, rows: rows, row_count: rows.size,
      truncated: false, duration_ms: 1, execution: nil
    )
  end

  describe ".supported?" do
    it "accepts every MVP visualization type (plan §12.2)" do
      expect(Visualization::ChartDataBuilder::SUPPORTED_TYPES)
        .to eq(%w[table kpi bar line pie donut area])
    end

    it "rejects types outside the MVP set" do
      expect(described_class.supported?("scatter")).to be(false)
    end
  end

  describe ".build with an unsupported type" do
    it "raises" do
      expect { described_class.build(visualization_type: "scatter", result: result([], [])) }
        .to raise_error(described_class::UnsupportedTypeError, /scatter/)
    end
  end

  describe ".build for a table" do
    let(:columns) { [ { name: "region", type: "string" }, { name: "total", type: "integer" } ] }
    let(:rows) { [ [ "north", 120 ], [ "south", 80 ] ] }

    it "carries the normalized columns as-is" do
      options = described_class.build(visualization_type: "table", result: result(columns, rows))

      expect(options["columns"]).to eq([ { "name" => "region", "type" => "string" },
                                         { "name" => "total", "type" => "integer" } ])
    end

    it "carries the rows as-is" do
      options = described_class.build(visualization_type: "table", result: result(columns, rows))

      expect(options["rows"]).to eq(rows)
    end

    it "accepts the string-keyed columns of a cached result" do
      cached = result(columns.map(&:stringify_keys), rows)

      expect(described_class.build(visualization_type: "table", result: cached)["columns"])
        .to eq([ { "name" => "region", "type" => "string" }, { "name" => "total", "type" => "integer" } ])
    end

    it "carries the configured title (§12.1 step 7)" do
      options = described_class.build(visualization_type: "table", result: result(columns, rows),
                                      visualization_options: { "title" => "Sales by region" })

      expect(options["title"]).to eq("Sales by region")
    end

    it "flags empty results" do
      options = described_class.build(visualization_type: "table", result: result(columns, []))

      expect(options["empty"]).to be(true)
    end
  end

  describe ".build for a KPI" do
    let(:columns) { [ { name: "region", type: "string" }, { name: "total_revenue", type: "integer" } ] }

    it "picks the first numeric cell of the first row" do
      options = described_class.build(visualization_type: "kpi", result: result(columns, [ [ "north", 120 ] ]))

      expect(options["value"]).to eq(120)
    end

    it "renders the plain format by default" do
      options = described_class.build(visualization_type: "kpi", result: result(columns, [ [ "north", 1200 ] ]))

      expect(options["formatted_value"]).to eq("1200")
    end

    it "renders the number format with thousands separators" do
      options = described_class.build(visualization_type: "kpi", result: result(columns, [ [ "north", 1_250_000 ] ]),
                                      visualization_options: { "format" => "number" })

      expect(options["formatted_value"]).to eq("1,250,000")
    end

    it "renders the number format with configured decimals" do
      options = described_class.build(visualization_type: "kpi",
                                      result: result([ { name: "avg", type: "number" } ], [ [ 1234.5 ] ]),
                                      visualization_options: { "format" => "number", "decimals" => 2 })

      expect(options["formatted_value"]).to eq("1,234.50")
    end

    it "renders the percent format" do
      options = described_class.build(visualization_type: "kpi", result: result(columns, [ [ "north", 0.125 ] ]),
                                      visualization_options: { "format" => "percent" })

      expect(options["formatted_value"]).to eq("12.5%")
    end

    it "renders the date format from an ISO datetime value" do
      options = described_class.build(visualization_type: "kpi",
                                      result: result([ { name: "day", type: "datetime" } ],
                                                     [ [ "2026-01-01T10:00:00Z" ] ]),
                                      visualization_options: { "format" => "date" })

      expect(options["formatted_value"]).to eq("2026-01-01")
    end

    it "honors the metric's stored format when the options carry none (§12.1 step 7)" do
      options = described_class.build(visualization_type: "kpi", result: result(columns, [ [ "north", 1200 ] ]),
                                      metric_formats: { "total_revenue" => "number" })

      expect(options["formatted_value"]).to eq("1,200")
    end

    it "ignores an unrecognized format instead of failing the render" do
      options = described_class.build(visualization_type: "kpi", result: result(columns, [ [ "north", 1200 ] ]),
                                      visualization_options: { "format" => "DROP TABLE" })

      expect(options["formatted_value"]).to eq("1200")
    end

    it "flags a result without rows as empty" do
      options = described_class.build(visualization_type: "kpi", result: result(columns, []))

      expect(options["empty"]).to be(true)
    end

    it "carries no formatted value for a result without rows" do
      options = described_class.build(visualization_type: "kpi", result: result(columns, []))

      expect(options["formatted_value"]).to be_nil
    end
  end

  # R-04 — the §12.2 chart types: the payload carries a ready-made ECharts
  # option object under "echarts"; the controller hands it to setOption
  # as-is (no result-to-chart logic in JavaScript).
  describe ".build for the chart types" do
    let(:columns) { [ { name: "region", type: "string" }, { name: "total_revenue", type: "integer" } ] }
    let(:rows) { [ [ "north", 120 ], [ "south", 80 ] ] }

    shared_examples "a chart payload" do |type|
      it "carries the wrapper shape" do
        options = described_class.build(visualization_type: type, result: result(columns, rows))

        expect(options).to include("type" => type, "title" => nil, "empty" => false)
      end

      it "carries the configured title" do
        options = described_class.build(visualization_type: type, result: result(columns, rows),
                                        visualization_options: { "title" => "Sales" })

        expect(options["title"]).to eq("Sales")
      end

      it "flags empty results and carries no ECharts option" do
        options = described_class.build(visualization_type: type, result: result(columns, []))

        expect(options["empty"]).to be(true)
        expect(options).not_to include("echarts")
      end

      it "omits the ECharts option when no column is plottable" do
        text_only = result([ { name: "region", type: "string" } ], [ [ "north" ] ])

        expect(described_class.build(visualization_type: type, result: text_only))
          .not_to include("echarts")
      end
    end

    describe "bar" do
      it_behaves_like "a chart payload", "bar"

      it "builds one series per numeric column over the category axis" do
        options = described_class.build(visualization_type: "bar", result: result(columns, rows))

        expect(options["echarts"]).to eq(
          "xAxis" => { "type" => "category", "data" => [ "north", "south" ] },
          "yAxis" => { "type" => "value" },
          "series" => [ { "name" => "total_revenue", "type" => "bar", "data" => [ 120, 80 ] } ],
          "legend" => { "show" => true },
          "tooltip" => { "trigger" => "axis" }
        )
      end

      it "honors the axis titles and the legend option" do
        options = described_class.build(visualization_type: "bar", result: result(columns, rows),
                                        visualization_options: { "x_axis_title" => "Region",
                                                                 "y_axis_title" => "Revenue",
                                                                 "legend" => false })

        expect(options["echarts"]["xAxis"]).to include("name" => "Region", "data" => [ "north", "south" ])
        expect(options["echarts"]["yAxis"]).to include("name" => "Revenue")
        expect(options["echarts"]["legend"]).to eq("show" => false)
      end

      it "draws one series per numeric column (multi-metric result)" do
        multi = result(
          [ { name: "region", type: "string" }, { name: "revenue", type: "integer" },
            { name: "cost", type: "number" } ],
          [ [ "north", 120, 30.5 ] ]
        )

        series = described_class.build(visualization_type: "bar", result: multi)["echarts"]["series"]

        expect(series).to eq([
          { "name" => "revenue", "type" => "bar", "data" => [ 120 ] },
          { "name" => "cost", "type" => "bar", "data" => [ 30.5 ] }
        ])
      end
    end

    describe "line" do
      it_behaves_like "a chart payload", "line"

      it "builds a line series without an area fill" do
        options = described_class.build(visualization_type: "line", result: result(columns, rows))

        expect(options["echarts"]["series"]).to eq([
          { "name" => "total_revenue", "type" => "line", "data" => [ 120, 80 ] }
        ])
      end
    end

    describe "area" do
      it_behaves_like "a chart payload", "area"

      it "builds a line series with an area fill" do
        options = described_class.build(visualization_type: "area", result: result(columns, rows))

        expect(options["echarts"]["series"]).to eq([
          { "name" => "total_revenue", "type" => "line", "data" => [ 120, 80 ], "areaStyle" => {} }
        ])
      end
    end

    describe "pie" do
      it_behaves_like "a chart payload", "pie"

      it "builds one slice per row from the first numeric column" do
        options = described_class.build(visualization_type: "pie", result: result(columns, rows))

        expect(options["echarts"]).to eq(
          "series" => [ {
            "type" => "pie", "radius" => "70%",
            "data" => [ { "name" => "north", "value" => 120 }, { "name" => "south", "value" => 80 } ]
          } ],
          "legend" => { "show" => true },
          "tooltip" => { "trigger" => "item" }
        )
      end
    end

    describe "donut" do
      it_behaves_like "a chart payload", "donut"

      it "is the pie with an inner radius" do
        options = described_class.build(visualization_type: "donut", result: result(columns, rows))

        expect(options["echarts"]["series"].first["radius"]).to eq([ "45%", "70%" ])
      end
    end

    describe "a cached result (string-keyed columns)" do
      it "renders identically to a fresh execution" do
        cached = result(columns.map(&:stringify_keys), rows)

        expect(described_class.build(visualization_type: "bar", result: cached)["echarts"]["series"])
          .to eq([ { "name" => "total_revenue", "type" => "bar", "data" => [ 120, 80 ] } ])
      end
    end
  end
end
