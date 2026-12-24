require "rails_helper"

RSpec.describe QueryEngine::MetricResolver do
  let(:organization) { create(:organization) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  before do
    # The §10.1 example metrics over the items schema.
    create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
    create(:metric, dataset: dataset, name: "transaction_count", field_name: "id", aggregation: "COUNT")
    create(:metric, dataset: dataset, name: "average_order", field_name: "amount", aggregation: "AVG")
  end

  def definition(metrics)
    QueryEngine::Definition.new("dataset" => dataset.slug, "metrics" => metrics)
  end

  def resolve_all(metrics, **options)
    described_class.resolve_all(definition(metrics), dataset: dataset, **options)
  end

  def code_for(metrics, **options)
    resolve_all(metrics, **options)
  rescue QueryEngine::ResolutionError => e
    e.code
  end

  it "resolves the §10.1 metrics to their physical columns and aggregations (AC 1)" do
    resolved = resolve_all(%w[total_revenue transaction_count average_order])

    expect(resolved.map(&:name)).to eq(%w[total_revenue transaction_count average_order])
    expect(resolved.map(&:column)).to eq(%w[amount id amount])
    expect(resolved.map(&:aggregation)).to eq(%w[SUM COUNT AVG])
    expect(resolved).to all(have_attributes(kind: :base, expression: nil, dependencies: {}))
  end

  it "rejects a name that is not a metric of this dataset" do
    expect(code_for([ "nope" ])).to eq(:unknown_field)
  end

  it "treats an inactive metric as unknown (deactivation hides it from new queries)" do
    create(:metric, dataset: dataset, name: "retired", field_name: "amount", aggregation: "SUM",
                    is_active: false)

    expect(code_for([ "retired" ])).to eq(:unknown_field)
  end

  it "does not resolve a metric of another dataset (T-02 rule)" do
    other = create(:dataset, :with_items_schema, organization: create(:organization))
    create(:metric, dataset: other, name: "foreign_metric", field_name: "amount", aggregation: "SUM")

    expect(code_for([ "foreign_metric" ])).to eq(:unknown_field)
  end

  describe "calculated metrics" do
    before do
      create(:metric, dataset: dataset, name: "revenue_per_order", field_name: nil, aggregation: nil,
                      expression: "total_revenue / transaction_count")
    end

    it "resolves to the expression plus the base dependencies it references" do
      resolved = described_class.resolve_field("revenue_per_order", dataset: dataset)

      expect(resolved).to have_attributes(kind: :calculated, expression: "total_revenue / transaction_count",
                                          aggregation: nil, column: nil)
      expect(resolved.dependencies.keys).to eq(%w[total_revenue transaction_count])
      expect(resolved.dependencies["total_revenue"])
        .to have_attributes(kind: :base, aggregation: "SUM", column: "amount")
      expect(resolved.dependencies["transaction_count"])
        .to have_attributes(kind: :base, aggregation: "COUNT", column: "id")
    end

    it "resolves references transitively through nested calculated metrics" do
      create(:metric, dataset: dataset, name: "doubled_revenue", field_name: nil, aggregation: nil,
                      expression: "revenue_per_order * 2")

      resolved = described_class.resolve_field("doubled_revenue", dataset: dataset)

      expect(resolved.dependencies.keys).to eq(%w[revenue_per_order])
      nested = resolved.dependencies["revenue_per_order"]
      expect(nested).to have_attributes(kind: :calculated, expression: "total_revenue / transaction_count")
      expect(nested.dependencies["total_revenue"]).to have_attributes(kind: :base, column: "amount")
    end

    it "rejects a reference to an inactive metric" do
      # The modeling validator rejects this shape; the resolver is defense
      # in depth, so the inactive reference is simulated by deactivating
      # the referenced metric after the referencing metric was saved.
      referencing = create(:metric, dataset: dataset, name: "uses_retired", field_name: nil,
                                    aggregation: nil, expression: "total_revenue + 1")
      retired = create(:metric, dataset: dataset, name: "retired", field_name: "amount",
                                aggregation: "SUM")
      metric_update(retired, is_active: false)
      metric_update(referencing, expression: "retired + 1")

      expect(code_for([ "uses_retired" ])).to eq(:unknown_field)
    end

    it "rejects a circular reference chain (defense in depth)" do
      # Modeling validation rejects cycles; both sides are saved without
      # validation to exercise the resolver's own guard.
      a = dataset.metrics.build(name: "cycle_a", expression: "cycle_b + 1")
      b = dataset.metrics.build(name: "cycle_b", expression: "cycle_a + 1")
      metric_save(a)
      metric_save(b)

      expect(code_for([ "cycle_a" ])).to eq(:circular_metric_reference)
    end

    it "rejects a reference the authorizer denies" do
      authorizer = QueryEngine::FieldAuthorizer.new
      allow(authorizer).to receive(:field_authorized?).with(an_instance_of(Metric)) do |metric|
        metric.name != "total_revenue"
      end

      expect(code_for([ "revenue_per_order" ], authorizer: authorizer)).to eq(:field_not_authorized)
    end
  end

  describe "permission hook (AC 3)" do
    it "passes each resolved field through the authorizer and rejects a denial" do
      authorizer = QueryEngine::FieldAuthorizer.new
      allow(authorizer).to receive(:field_authorized?).and_return(false)

      expect(code_for(%w[total_revenue], authorizer: authorizer)).to eq(:field_not_authorized)
    end

    it "invokes the authorizer once per requested metric" do
      authorizer = instance_double(QueryEngine::FieldAuthorizer, field_authorized?: true)
      resolve_all(%w[total_revenue average_order], authorizer: authorizer)

      expect(authorizer).to have_received(:field_authorized?).twice
    end
  end

  # DatasetVersion rows are immutable at the model level; metrics are not,
  # but a couple of specs need to persist shapes the modeling validator
  # would reject, so they bypass the instance validations explicitly.
  # validate: false also skips the before_validation callback that derives
  # organization_id, so it is set here.
  def metric_save(metric)
    metric.organization_id ||= metric.dataset.organization_id
    metric.save!(validate: false)
  end

  def metric_update(metric, attributes)
    metric.class.where(id: metric.id).update_all(attributes.transform_keys(&:to_s))
    metric.reload
  end
end
