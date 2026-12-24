require "rails_helper"

RSpec.describe QueryEngine::Validator do
  let(:organization) { create(:organization) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  before do
    create(:dimension, dataset: dataset, name: "hidden", field_name: "name",
                       data_type: "string", groupable: false, filterable: false)
    create(:dimension, dataset: dataset, name: "region", field_name: "name", data_type: "string")
    create(:dimension, dataset: dataset, name: "updated", field_name: "updated_at", data_type: "datetime")
    create(:dimension, dataset: dataset, name: "active_flag", field_name: "active", data_type: "boolean")
    create(:dimension, dataset: dataset, name: "amount_dim", field_name: "amount", data_type: "number")
    create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
    create(:metric, dataset: dataset, name: "order_count", field_name: "id", aggregation: "COUNT")
  end

  def base_payload(overrides = {})
    {
      "dataset" => dataset.slug,
      "dimensions" => [ "region" ],
      "metrics" => [ "total_revenue" ],
      "filters" => [ { "field" => "region", "operator" => "equals", "value" => "completed" } ],
      "sort" => [ { "field" => "total_revenue", "direction" => "desc" } ],
      "limit" => 100
    }.merge(overrides)
  end

  def validate(payload = base_payload, within: nil)
    described_class.validate(payload, organization: within || organization)
  end

  def codes(payload, within: nil)
    validate(payload, within: within).errors.map(&:code)
  end

  def filter(field, operator, value = :absent)
    entry = { "field" => field, "operator" => operator }
    entry["value"] = value unless value == :absent
    entry
  end

  # AC 1 — the §11.2-style definition passes validation.
  it "accepts a valid §11.2-style definition" do
    expect(validate).to be_valid
  end

  it "returns the parsed definition for downstream resolution" do
    expect(validate.definition).to be_a(QueryEngine::Definition)
  end

  # AC 2 — the rejection matrix: every violation surfaces its stable code.
  it "rejects each semantic violation with its stable code (AC 2 matrix)" do
    results = rejection_cases.to_h { |label, _, payload| [ label, codes(payload) ] }
    expected = rejection_cases.to_h { |label, code, _| [ label, [ code ] ] }

    expect(results).to eq(expected)
  end

  def rejection_cases
    [
      [ :unknown_dataset, :unknown_dataset, base_payload("dataset" => "nope") ],
      [ :unknown_field, :unknown_field, base_payload("dimensions" => [ "region", "nope" ]) ],
      [ :unsupported_operator, :unsupported_operator, base_payload("filters" => [ filter("region", "regex", "x") ]) ],
      [ :payload_too_large, :payload_too_large, base_payload("dimensions" => [ "x" * 70_000 ]) ],
      [ :invalid_dimensions, :invalid_dimensions, base_payload("dimensions" => "region") ],
      [ :invalid_limit, :invalid_limit, base_payload("limit" => "100") ],
      [ :invalid_sort_direction, :invalid_sort_direction,
        base_payload("sort" => [ { "field" => "total_revenue", "direction" => "ascending" } ]) ],
      [ :limit_too_large, :limit_too_large, base_payload("limit" => described_class::MAX_LIMIT + 1) ],
      [ :too_many_dimensions, :too_many_dimensions,
        base_payload("dimensions" => Array.new(described_class::MAX_DIMENSIONS + 1, "region")) ],
      [ :too_many_metrics, :too_many_metrics,
        base_payload("metrics" => Array.new(described_class::MAX_METRICS + 1, "total_revenue")) ],
      [ :too_many_filters, :too_many_filters,
        base_payload("filters" => Array.new(described_class::MAX_FILTERS + 1) { filter("region", "equals", "x") }) ],
      [ :too_many_sorts, :too_many_sorts,
        base_payload("sort" => Array.new(described_class::MAX_SORTS + 1) { { "field" => "region", "direction" => "asc" } }) ],
      [ :list_too_large, :list_too_large,
        base_payload("filters" => [ filter("region", "in", Array.new(described_class::MAX_LIST_VALUES + 1) { |i| "v#{i}" }) ]) ],
      [ :field_not_groupable, :field_not_groupable, base_payload("dimensions" => [ "hidden" ]) ],
      [ :field_not_filterable, :field_not_filterable, base_payload("filters" => [ filter("hidden", "equals", "x") ]) ],
      [ :string_value_on_number_field, :incompatible_value_type,
        base_payload("filters" => [ filter("amount_dim", "equals", "abc") ]) ],
      [ :string_value_on_boolean_field, :incompatible_value_type,
        base_payload("filters" => [ filter("active_flag", "equals", "yes") ]) ],
      [ :number_value_on_datetime_field, :incompatible_value_type,
        base_payload("filters" => [ filter("updated", "equals", 7) ]) ],
      [ :string_value_on_metric_field, :incompatible_value_type,
        base_payload("filters" => [ filter("total_revenue", "greater_than", "abc") ]) ],
      [ :contains_on_number_field, :incompatible_value_type,
        base_payload("filters" => [ filter("amount_dim", "contains", "a") ]) ],
      [ :between_with_one_value, :invalid_filter_value,
        base_payload("filters" => [ filter("amount_dim", "between", [ 1 ]) ]) ],
      [ :between_with_three_values, :invalid_filter_value,
        base_payload("filters" => [ filter("amount_dim", "between", [ 1, 2, 3 ]) ]) ],
      [ :in_with_scalar_value, :invalid_filter_value,
        base_payload("filters" => [ filter("region", "in", "x") ]) ],
      [ :is_null_with_value, :invalid_filter_value,
        base_payload("filters" => [ filter("region", "is_null", "x") ]) ],
      [ :is_not_null_with_value, :invalid_filter_value,
        base_payload("filters" => [ filter("region", "is_not_null", 5) ]) ],
      [ :bad_element_inside_in_list, :incompatible_value_type,
        base_payload("filters" => [ filter("region", "in", [ "a", 5 ]) ]) ],
      [ :bad_element_inside_between, :incompatible_value_type,
        base_payload("filters" => [ filter("amount_dim", "between", [ 1, "b" ]) ]) ]
    ]
  end

  it "reports structural failures through the same error surface" do
    expect(codes(base_payload("filters" => "region = 'x'"))).to eq([ :invalid_filters ])
  end

  it "leaves the definition absent when the payload is structurally invalid" do
    expect(validate(base_payload("filters" => "region = 'x'")).definition).to be_nil
  end

  it "collects every violation, not only the first" do
    payload = base_payload("dimensions" => [ "nope" ], "filters" => [ filter("region", "regex", "x") ])

    expect(codes(payload)).to contain_exactly(:unknown_field, :unsupported_operator)
  end

  it "reports each filter's violations separately" do
    payload = base_payload(
      "filters" => [ filter("region", "regex", "x"), filter("amount_dim", "equals", "abc") ]
    )

    expect(codes(payload)).to contain_exactly(:unsupported_operator, :incompatible_value_type)
  end

  describe "value typing (AC 2: wrong types rejected)" do
    it "accepts values matching the declared field types" do
      expect(validate(base_payload("filters" => typed_filters))).to be_valid
    end

    def typed_filters
      [
        filter("region", "equals", "completed"),
        filter("amount_dim", "between", [ 1, 10 ]),
        filter("active_flag", "equals", true),
        filter("updated", "greater_than", "2026-01-01 00:00:00"),
        filter("total_revenue", "less_than_or_equal", 99.5),
        filter("region", "in", [ "a", "b" ]),
        filter("region", "contains", "comp"),
        filter("region", "is_null")
      ]
    end

    it "accepts every §11.3 operator on a compatible field" do
      expect(validate(base_payload("filters" => operator_filters))).to be_valid
    end

    def operator_filters
      special = { "between" => [ 1, 5 ], "in" => [ 1, 2 ], "not_in" => [ 1, 2 ],
                  "is_null" => nil, "is_not_null" => nil }
      described_class::OPERATORS.reject { |operator| operator == "contains" }.map do |operator|
        filter("amount_dim", operator, special.fetch(operator, 5))
      end + [ filter("region", "contains", "comp") ]
    end

    it "accepts sorting by a dimension or a metric" do
      payload = base_payload(
        "sort" => [ { "field" => "region", "direction" => "asc" },
                    { "field" => "order_count", "direction" => "desc" } ]
      )

      expect(validate(payload)).to be_valid
    end
  end

  # AC 3 — hostile strings are identifiers/operators/values, never code.
  describe "injection negatives (AC 3)" do
    it "treats SQL fragments in identifier positions as unknown identifiers" do
      expect(codes(identifier_injection_payload)).to contain_exactly(:unknown_field, :unknown_field, :unknown_field)
    end

    def identifier_injection_payload
      base_payload(
        "dimensions" => [ "region; DROP TABLE datasets" ],
        "filters" => [ filter("region' OR '1'='1", "equals", "x") ],
        "sort" => [ { "field" => "region--", "direction" => "asc" } ]
      )
    end

    it "treats SQL fragments in the operator position as unsupported operators" do
      payload = base_payload(
        "filters" => [ filter("region", "equals OR 1=1", "x"), filter("region", "equals; --", "x") ]
      )

      expect(codes(payload)).to contain_exactly(:unsupported_operator, :unsupported_operator)
    end

    it "treats SQL fragments in the dataset position as an unknown dataset" do
      expect(codes(base_payload("dataset" => "sales; DROP TABLE datasets"))).to eq([ :unknown_dataset ])
    end

    it "keeps a hostile string in the value position as data, never as code" do
      hostile = "completed'; DELETE FROM datasets; --"

      expect(validate(base_payload("filters" => [ filter("region", "equals", hostile) ])).definition.filters.first["value"])
        .to eq(hostile)
    end

    it "survives fuzz-ish hostile payloads without raising" do
      results = hostile_payloads.map { |payload| validate(payload) }

      expect(results).to all(be_a(described_class::Result))
    end

    def hostile_payloads
      [
        nil, 42, true, [], { "dataset" => [] }, { "dataset" => "sales", "\u0000" => 1 },
        base_payload("filters" => [ filter("region", "equals", [ [ [ 1 ] ] ]) ]),
        base_payload("limit" => 10**20),
        base_payload("dimensions" => [ "region\u0000" ]),
        base_payload("filters" => [ filter("region", "equals", { "$gt" => 1 }) ])
      ]
    end
  end

  it "never mutates the payload it validates" do
    payload = base_payload
    snapshot = JSON.parse(payload.to_json)

    validate(payload)

    expect(payload).to eq(snapshot)
  end

  it "resolves the dataset only inside the caller's organization (T-02 rule)" do
    create(:dataset, :with_items_schema, organization: create(:organization), name: "Foreign dataset")

    expect(codes(base_payload("dataset" => "foreign-dataset"))).to eq([ :unknown_dataset ])
  end

  it "treats an inactive metric as an unknown field" do
    create(:metric, dataset: dataset, name: "retired", field_name: "amount",
                    aggregation: "SUM", is_active: false)

    expect(codes(base_payload("metrics" => [ "retired" ]))).to eq([ :unknown_field ])
  end
end
