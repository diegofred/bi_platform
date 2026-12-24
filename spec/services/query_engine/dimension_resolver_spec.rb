require "rails_helper"

RSpec.describe QueryEngine::DimensionResolver do
  let(:organization) { create(:organization) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  before do
    # The §10.1 example vocabulary, mapped onto the items schema.
    create(:dimension, dataset: dataset, name: "customer", field_name: "name", data_type: "string")
    create(:dimension, dataset: dataset, name: "region", field_name: "name", data_type: "string")
    create(:dimension, dataset: dataset, name: "transaction_date", field_name: "updated_at", data_type: "datetime")
    create(:dimension, dataset: dataset, name: "product", field_name: "name", data_type: "string")
    create(:dimension, dataset: dataset, name: "status", field_name: "active", data_type: "boolean")
  end

  def definition(dimensions)
    QueryEngine::Definition.new("dataset" => dataset.slug, "dimensions" => dimensions)
  end

  def resolve_all(dimensions, **options)
    described_class.resolve_all(definition(dimensions), dataset: dataset, **options)
  end

  def code_for(dimensions, **options)
    resolve_all(dimensions, **options)
  rescue QueryEngine::ResolutionError => e
    e.code
  end

  it "resolves the §10.1 dimensions to their physical columns and types (AC 1)" do
    resolved = resolve_all(%w[customer region transaction_date product status])

    expect(resolved.map(&:name)).to eq(%w[customer region transaction_date product status])
    expect(resolved.map(&:column)).to eq(%w[name name updated_at name active])
    expect(resolved.map(&:data_type)).to eq(%w[string string datetime string boolean])
    expect(resolved).to all(have_attributes(groupable: true, filterable: true))
  end

  it "rejects a name that is not a dimension of this dataset" do
    expect(code_for([ "nope" ])).to eq(:unknown_field)
  end

  it "does not resolve a dimension of another dataset (T-02 rule)" do
    other = create(:dataset, :with_items_schema, organization: create(:organization))
    create(:dimension, dataset: other, name: "foreign_dim", field_name: "name", data_type: "string")

    expect(code_for([ "foreign_dim" ])).to eq(:unknown_field)
  end

  it "rejects a non-groupable dimension in the grouping context" do
    create(:dimension, dataset: dataset, name: "hidden", field_name: "name", data_type: "string",
                       groupable: false)

    expect(code_for([ "hidden" ])).to eq(:field_not_groupable)
  end

  it "resolves a non-groupable dimension for filter and sort contexts" do
    create(:dimension, dataset: dataset, name: "hidden", field_name: "name", data_type: "string",
                       groupable: false)

    resolved = described_class.resolve_field("hidden", dataset: dataset)

    expect(resolved.column).to eq("name")
    expect(resolved.groupable).to be(false)
  end

  it "resolves a single field for filter and sort references" do
    resolved = described_class.resolve_field("transaction_date", dataset: dataset)

    expect(resolved).to have_attributes(name: "transaction_date", column: "updated_at", data_type: "datetime")
  end

  describe "permission hook (AC 3)" do
    it "passes each resolved field through the authorizer and rejects a denial" do
      authorizer = QueryEngine::FieldAuthorizer.new
      allow(authorizer).to receive(:field_authorized?).and_return(false)

      expect(code_for(%w[region], authorizer: authorizer)).to eq(:field_not_authorized)
    end

    it "invokes the authorizer once per requested field" do
      authorizer = instance_double(QueryEngine::FieldAuthorizer, field_authorized?: true)
      resolve_all(%w[region status], authorizer: authorizer)

      expect(authorizer).to have_received(:field_authorized?).twice
    end
  end
end
