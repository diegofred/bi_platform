require "rails_helper"

RSpec.describe QueryEngine::RelationshipResolver do
  let(:organization) { create(:organization) }

  def view_dataset(table_ids)
    create(:dataset, organization: organization, name: "Live query",
                     materialization_strategy: "view", definition: { "source_tables" => table_ids })
  end

  def org_table(name)
    create(:data_table, data_source: create(:data_source, organization: organization), table_name: name)
  end

  def resolve(dataset)
    definition = QueryEngine::Definition.new("dataset" => dataset.slug)
    QueryEngine::DatasetResolver.resolve(definition, organization: organization)
  end

  def plan(target, **options)
    described_class.plan(target, organization: organization, **options)
  end

  def code_for(target, **options)
    plan(target, **options)
  rescue QueryEngine::ResolutionError => e
    e.code
  end

  it "needs no joins for a materialized dataset (single analytics table)" do
    dataset = create(:dataset, :with_items_schema, organization: organization)
    target = resolve(dataset).target

    expect(plan(target)).to be_empty
  end

  it "needs no joins for a single-table view dataset" do
    dataset = view_dataset([ org_table("solo_table").id ])
    target = resolve(dataset).target

    expect(plan(target)).to be_empty
  end

  context "with two related source tables" do
    let(:left_dataset) do
      create(:dataset, :with_schema, organization: organization, source_table_name: "orders_main")
    end
    let(:right_dataset) do
      create(:dataset, :with_schema, organization: organization, source_table_name: "customers_ref")
    end
    let(:relationship) do
      create(:dataset_relationship, dataset: left_dataset, related_dataset: right_dataset,
                                    cardinality: "many_to_one", source_key: "id", target_key: "id")
    end
    let(:dataset) do
      view_dataset([ left_dataset.definition_source_table_ids.first,
                     right_dataset.definition_source_table_ids.first ])
    end

    before { relationship }

    it "plans the join along the validated relationship only (AC 2)" do
      target = resolve(dataset).target
      steps = plan(target)

      expect(steps.size).to eq(1)
      expect(steps.first).to have_attributes(left_key: "id", right_key: "id",
                                             relationship: relationship)
      expect(steps.first.left.name).to eq("orders_main")
      expect(steps.first.right.name).to eq("customers_ref")
    end

    it "rejects a pair with no relationship between them" do
      relationship.destroy!
      target = resolve(dataset).target

      expect(code_for(target)).to eq(:unrelatable_datasets)
    end

    it "rejects an ambiguous pair (several active relationships)" do
      # Modeling validation refuses a second active relationship for the
      # pair; the resolver is defense in depth, so the duplicate is saved
      # without validations.
      duplicate = relationship.class.new(organization: organization, dataset: right_dataset,
                                         related_dataset: left_dataset, relationship_type: "foreign_key",
                                         cardinality: "one_to_one", source_key: "id", target_key: "id",
                                         status: "active")
      duplicate.save!(validate: false)
      target = resolve(dataset).target

      expect(code_for(target)).to eq(:ambiguous_join)
    end

    it "rejects a traversal that would fan out the left table's rows (S-03 rule)" do
      relationship.update!(cardinality: "one_to_many")
      target = resolve(dataset).target

      expect(code_for(target)).to eq(:unrelatable_datasets)
    end

    it "rejects a pair whose only relationship has type-incompatible keys" do
      # Modeling validation refuses incompatible keys; the right dataset's
      # snapshot gains a text column and the relationship is re-pointed at
      # it without validations to exercise the resolver's own type check.
      key_column = { "name" => "code", "type" => "text", "nullable" => true }
      version = right_dataset.dataset_versions.find_by(version: right_dataset.current_version)
      snapshot = version.schema_snapshot
      snapshot["tables"].first["columns"] << key_column
      DatasetVersion.where(id: version.id).update_all(schema_snapshot: snapshot)
      relationship.class.where(id: relationship.id).update_all(target_key: "code")
      target = resolve(dataset).target

      expect(code_for(target)).to eq(:unrelatable_datasets)
    end

    it "rejects a join whose endpoint datasets the authorizer denies (AC 3)" do
      authorizer = QueryEngine::FieldAuthorizer.new
      allow(authorizer).to receive(:dataset_authorized?).and_return(false)
      target = resolve(dataset).target

      expect(code_for(target, authorizer: authorizer)).to eq(:dataset_not_authorized)
    end
  end

  describe "join depth and count limit (AC 2, plan §11.4)" do
    def chain(length)
      datasets = Array.new(length) do |index|
        create(:dataset, :with_schema, organization: organization, source_table_name: "chain_#{index}")
      end
      datasets.each_cons(2) do |left, right|
        create(:dataset_relationship, dataset: left, related_dataset: right,
                                      cardinality: "many_to_one", source_key: "id", target_key: "id")
      end
      datasets
    end

    it "accepts a chain at the limit boundary (#{described_class::MAX_JOINS} joins)" do
      datasets = chain(described_class::MAX_JOINS + 1)
      dataset = view_dataset(datasets.flat_map(&:definition_source_table_ids))
      target = resolve(dataset).target

      expect(plan(target).size).to eq(described_class::MAX_JOINS)
    end

    it "rejects a chain beyond the limit" do
      datasets = chain(described_class::MAX_JOINS + 2)
      dataset = view_dataset(datasets.flat_map(&:definition_source_table_ids))
      target = resolve(dataset).target

      expect(code_for(target)).to eq(:too_many_joins)
    end
  end
end
