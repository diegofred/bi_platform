require "rails_helper"

RSpec.describe QueryEngine::Definition do
  # The plan §11.2 example shape, with a dataset slug standing in for "sales".
  def payload(overrides = {})
    {
      "dataset" => "sales",
      "dimensions" => [ "region", "month" ],
      "metrics" => [ "total_revenue" ],
      "filters" => [ { "field" => "status", "operator" => "equals", "value" => "completed" } ],
      "sort" => [ { "field" => "total_revenue", "direction" => "desc" } ],
      "limit" => 100
    }.merge(overrides)
  end

  def from(payload)
    described_class.from_payload(payload)
  end

  def code_of(payload)
    from(payload)
    nil
  rescue described_class::Malformed => e
    e.code
  end

  it "normalizes dataset, dimensions, metrics and limit" do
    expect(from(payload)).to have_attributes(
      dataset: "sales", dimensions: [ "region", "month" ],
      metrics: [ "total_revenue" ], limit: 100
    )
  end

  it "normalizes filters to string-keyed {field, operator, value} triples" do
    expect(from(payload).filters).to eq(
      [ { "field" => "status", "operator" => "equals", "value" => "completed" } ]
    )
  end

  it "normalizes sort entries to string-keyed {field, direction} pairs" do
    expect(from(payload).sort).to eq([ { "field" => "total_revenue", "direction" => "desc" } ])
  end

  it "defaults the optional collections and limit" do
    expect(from({ "dataset" => "sales" })).to have_attributes(
      dimensions: [], metrics: [], filters: [], sort: [], limit: nil
    )
  end

  it "accepts symbol-keyed hashes like Ruby callers pass them" do
    symbolized = payload("filters" => [ { field: "status", operator: "equals", value: "completed" } ])

    expect(from(symbolized).filters).to eq(
      [ { "field" => "status", "operator" => "equals", "value" => "completed" } ]
    )
  end

  it "parses a JSON string payload" do
    expect(from(payload.to_json).dataset).to eq("sales")
  end

  it "reports the serialized payload size" do
    expect(from(payload).payload_bytes).to eq(payload.to_json.bytesize)
  end

  describe "structural rejections (stable codes)" do
    it "rejects non-object payloads and invalid JSON" do
      expect([ nil, [ payload ], "{not json" ].map { |entry| code_of(entry) }).to all(eq(:malformed_definition))
    end

    it "rejects a missing, non-string or empty dataset" do
      expect([ nil, 42, "" ].map { |entry| code_of(payload("dataset" => entry)) }).to all(eq(:invalid_dataset))
    end

    it "rejects dimensions/metrics that are not arrays of non-empty strings" do
      bad_dimensions = [ "region", [ "region", 3 ], [ "" ] ]

      expect(bad_dimensions.map { |entry| code_of(payload("dimensions" => entry)) }).to all(eq(:invalid_dimensions))
    end

    it "rejects metrics that are not arrays of non-empty strings" do
      expect(code_of(payload("metrics" => [ "" ]))).to eq(:invalid_metrics)
    end

    it "rejects malformed filter entries" do
      expect(malformed_filters.map { |entry| code_of(payload("filters" => entry)) }).to all(eq(:invalid_filters))
    end

    def malformed_filters
      [
        "status = completed", [ "status" ],
        [ { "operator" => "equals", "value" => 1 } ],
        [ { "field" => "status", "operator" => "" } ],
        [ { "field" => "f", "operator" => "o", "extra" => 1 } ]
      ]
    end

    it "rejects malformed sort entries" do
      bad_sorts = [ [ { "field" => "total_revenue" } ], [ { "field" => "f", "direction" => "desc", "x" => 1 } ] ]

      expect(bad_sorts.map { |entry| code_of(payload("sort" => entry)) }).to all(eq(:invalid_sort))
    end

    it "rejects a limit that is not a positive integer" do
      bad_limits = [ 0, -5, "100", 1.5, true ]

      expect(bad_limits.map { |entry| code_of(payload("limit" => entry)) }).to all(eq(:invalid_limit))
    end
  end
end
