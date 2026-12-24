require "rails_helper"

# R-07 — model specs for the §13.3 global filter contract: the save-time
# validation of filters_configuration (shape, ids, labels, types,
# operators, and explicit per-widget mappings to filterable,
# type-compatible dimensions), the read-time value coercion, and the
# merged effective definition (only explicitly mapped widgets are
# affected — plan §13.3: no name-matching).
RSpec.describe Dashboard do
  describe "global filters (plan §13.3)" do
    let(:organization) { create(:organization) }
    let(:dashboard) { create(:dashboard, organization: organization) }
    # A widget whose report models the connector_items fixture schema: the
    # dataset carries the string dimension "name" and the metric
    # "total_revenue" (a same-named-field trap for the mapping checks).
    let(:widget) do
      create(:dashboard_widget, dashboard: dashboard,
                                report: create(:report, :with_items_definition,
                                                       organization: organization))
    end
    let(:dimension_name) { widget.report.dataset.dimensions.find_by(name: "name") }

    describe "save-time validation" do
      it "accepts a valid declaration with an explicit mapping" do
        dashboard.filters_configuration = {
          "filters" => [ { "id" => "region", "label" => "Region", "data_type" => "string",
                           "operator" => "equals", "mappings" => { widget.id.to_s => "name" } } ]
        }

        expect(dashboard).to be_valid
      end

      it "accepts an empty configuration and a filter without mappings" do
        dashboard.filters_configuration = {
          "filters" => [ { "id" => "f1", "label" => "Any", "data_type" => "string",
                           "operator" => "is_null", "mappings" => {} } ]
        }

        expect(dashboard).to be_valid
      end

      it "rejects a non-array filters value" do
        dashboard.filters_configuration = { "filters" => "all" }

        expect(dashboard).not_to be_valid
        expect(dashboard.errors[:filters_configuration]).to include("filters must be an array")
      end

      it "rejects unknown keys with a stable message" do
        dashboard.filters_configuration = {
          "filters" => [ { "id" => "f1", "label" => "F", "data_type" => "string",
                           "operator" => "equals", "mappings" => {}, "surprise" => 1 } ]
        }

        expect(dashboard).not_to be_valid
        expect(dashboard.errors[:filters_configuration]).to include("each filter carries unknown keys")
      end

      it "rejects bad ids, blank labels and duplicate ids with stable messages" do
        dashboard.filters_configuration = {
          "filters" => [
            { "id" => "bad id!", "label" => "", "data_type" => "string", "operator" => "equals", "mappings" => {} },
            { "id" => "dup", "label" => "A", "data_type" => "string", "operator" => "equals", "mappings" => {} },
            { "id" => "dup", "label" => "B", "data_type" => "string", "operator" => "equals", "mappings" => {} }
          ]
        }

        expect(dashboard).not_to be_valid
        messages = dashboard.errors[:filters_configuration].join(" | ")
        expect(messages).to include("filter id must be 1-64 letters, digits, hyphens or underscores")
        expect(messages).to include('filter id "dup" is declared more than once')
      end

      it "rejects an operator outside the global filter set" do
        dashboard.filters_configuration = {
          "filters" => [ { "id" => "f1", "label" => "F", "data_type" => "number",
                           "operator" => "between", "mappings" => {} } ]
        }

        expect(dashboard).not_to be_valid
        expect(dashboard.errors[:filters_configuration].join)
          .to include("must use one of the operators")
      end

      it "rejects a mapping to an unknown widget" do
        dashboard.filters_configuration = {
          "filters" => [ { "id" => "f1", "label" => "F", "data_type" => "string",
                           "operator" => "equals", "mappings" => { "999999" => "name" } } ]
        }

        expect(dashboard).not_to be_valid
        expect(dashboard.errors[:filters_configuration].join).to include("maps an unknown widget")
      end

      it "rejects a mapping to a metric (non-dimension) of the dataset" do
        widget # the report carries the "total_revenue" metric
        dashboard.filters_configuration = {
          "filters" => [ { "id" => "f1", "label" => "F", "data_type" => "number",
                           "operator" => "equals", "mappings" => { widget.id.to_s => "total_revenue" } } ]
        }

        expect(dashboard).not_to be_valid
        expect(dashboard.errors[:filters_configuration].join)
          .to include('which is not a dimension of that widget\'s dataset')
      end

      it "rejects a type-incompatible mapping" do
        dashboard.filters_configuration = {
          "filters" => [ { "id" => "f1", "label" => "F", "data_type" => "number",
                           "operator" => "equals", "mappings" => { widget.id.to_s => "name" } } ]
        }

        expect(dashboard).not_to be_valid
        expect(dashboard.errors[:filters_configuration].join).to include("which is incompatible with the filter's number type")
      end

      it "rejects a mapping to a non-filterable dimension" do
        create(:dimension, dataset: widget.report.dataset, name: "secret", field_name: "name",
                           data_type: "string", filterable: false)
        dashboard.filters_configuration = {
          "filters" => [ { "id" => "f1", "label" => "F", "data_type" => "string",
                           "operator" => "equals", "mappings" => { widget.id.to_s => "secret" } } ]
        }

        expect(dashboard).not_to be_valid
        expect(dashboard.errors[:filters_configuration].join).to include("which cannot be used for filtering")
      end
    end

    describe "#filter_definitions" do
      it "normalizes the stored declaration with integer widget-id mapping keys" do
        dashboard.filters_configuration = {
          "filters" => [ { "id" => "region", "label" => "Region", "data_type" => "string",
                           "operator" => "equals", "mappings" => { widget.id.to_s => "name" } },
                         "garbage" ]
        }

        expect(dashboard.filter_definitions).to contain_exactly(
          hash_including(id: "region", label: "Region", data_type: "string", operator: "equals",
                         mappings: { widget.id => "name" })
        )
      end
    end

    describe "#applied_filters" do
      let(:configuration) do
        { "filters" => [ { "id" => "region", "label" => "Region", "data_type" => "string",
                           "operator" => "equals", "mappings" => { widget.id.to_s => "name" } },
                         { "id" => "min_amount", "label" => "Min amount", "data_type" => "number",
                           "operator" => "greater_than", "mappings" => {} },
                         { "id" => "missing_rows", "label" => "Missing", "data_type" => "string",
                           "operator" => "is_null", "mappings" => {} } ] }
      end

      before { dashboard.update!(filters_configuration: configuration) }

      it "coerces a number value and passes strings through" do
        applied = dashboard.applied_filters("region" => "item 1", "min_amount" => "120")

        expect(applied).to include(
          hash_including(id: "region", applied: true, value: "item 1", error: nil),
          hash_including(id: "min_amount", applied: true, value: 120)
        )
      end

      it "reports a coercion error instead of applying an impossible value" do
        applied = dashboard.applied_filters("min_amount" => "12,5 USD")

        expect(applied).to include(
          hash_including(id: "min_amount", applied: false, error: "expects a number")
        )
      end

      it "ignores undeclared filter ids and treats a blank value as not applied" do
        applied = dashboard.applied_filters("hostile_id" => "x", "region" => "")

        expect(applied).to include(
          hash_including(id: "region", applied: false, raw: ""),
          hash_including(id: "missing_rows", applied: false)
        )
      end

      it "applies a null operator without a value even on a blank input" do
        applied = dashboard.applied_filters("missing_rows" => "")

        expect(applied).to include(hash_including(id: "missing_rows", applied: true, value: nil))
      end
    end

    describe "#effective_definition_for" do
      let(:configuration) do
        { "filters" => [ { "id" => "region", "label" => "Region", "data_type" => "string",
                           "operator" => "equals", "mappings" => { widget.id.to_s => "name" } } ] }
      end

      before { dashboard.update!(filters_configuration: configuration) }

      it "merges only the filters explicitly mapped to the widget" do
        applied = dashboard.applied_filters("region" => "item 1")

        merged = dashboard.effective_definition_for(widget, applied)

        expect(merged["dataset"]).to eq(widget.report.query_definition["dataset"])
        expect(merged["filters"]).to eq([ { "field" => "name", "operator" => "equals", "value" => "item 1" } ])
      end

      it "leaves a widget without an explicit mapping untouched" do
        other = create(:dashboard_widget, dashboard: dashboard)
        applied = dashboard.applied_filters("region" => "item 1")

        expect(dashboard.effective_definition_for(other, applied)).to be_nil
      end

      it "omits the value key for a null operator" do
        dashboard.update!(filters_configuration: {
          "filters" => [ { "id" => "region", "label" => "Region", "data_type" => "string",
                           "operator" => "is_not_null", "mappings" => { widget.id.to_s => "name" } } ]
        })
        applied = dashboard.applied_filters("region" => "1")

        merged = dashboard.effective_definition_for(widget, applied)

        expect(merged["filters"]).to eq([ { "field" => "name", "operator" => "is_not_null" } ])
      end

      it "returns nil when no filter is applied" do
        expect(dashboard.effective_definition_for(widget, dashboard.applied_filters({}))).to be_nil
      end
    end

    describe "#next_filter_id" do
      it "returns an id that is not already declared" do
        dashboard.update!(filters_configuration: {
          "filters" => [ { "id" => "filter_1", "label" => "F", "data_type" => "string",
                           "operator" => "equals", "mappings" => {} } ]
        })

        expect(dashboard.next_filter_id).to eq("filter_2")
      end
    end
  end
end
