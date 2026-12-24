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
    it "accepts table" do
      expect(described_class.supported?("table")).to be(true)
    end

    it "accepts kpi" do
      expect(described_class.supported?("kpi")).to be(true)
    end

    it "rejects the types R-04 will add" do
      expect(described_class.supported?("bar")).to be(false)
    end
  end

  describe ".build with an unsupported type" do
    it "raises" do
      expect { described_class.build(visualization_type: "bar", result: result([], [])) }
        .to raise_error(described_class::UnsupportedTypeError, /bar/)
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
end
