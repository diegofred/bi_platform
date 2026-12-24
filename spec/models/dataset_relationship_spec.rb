require "rails_helper"

RSpec.describe DatasetRelationship, type: :model do
  let(:organization) { create(:organization) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }
  let(:related_dataset) { create(:dataset, :with_items_schema, organization: organization) }

  it "defaults to an active foreign-key relationship owned by the dataset's organization" do
    relationship = create(:dataset_relationship, dataset: dataset, related_dataset: related_dataset)

    expect(relationship.status).to eq("active")
    expect(relationship.relationship_type).to eq("foreign_key")
    expect(relationship.organization).to eq(organization)
  end

  describe "cardinality allowlist (S-03 AC 3)" do
    it "accepts exactly the three controlled cardinalities" do
      %w[many_to_one one_to_many one_to_one].each do |cardinality|
        expect(build(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                     cardinality: cardinality)).to be_valid
      end
    end

    it "rejects other cardinalities with the stable :unsupported_cardinality code" do
      relationship = build(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                           cardinality: "many_to_many")

      expect(relationship).not_to be_valid
      expect(relationship.errors.details[:cardinality]).to include(error: :unsupported_cardinality)
      expect(relationship.errors[:cardinality].join).to include("many_to_many")
    end
  end

  describe "relationship_type allowlist (plan §10.3: no SQL in the modeling surface)" do
    it "rejects types outside the allowlist" do
      relationship = build(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                           relationship_type: "expression")

      expect(relationship).not_to be_valid
      expect(relationship.errors.details[:relationship_type]).to include(error: :unsupported_relationship_type)
    end
  end

  describe "tenant isolation (S-03 AC 1)" do
    it "rejects a related_dataset from another organization" do
      foreign = create(:dataset, :with_items_schema)

      relationship = build(:dataset_relationship, dataset: dataset, related_dataset: foreign)

      expect(relationship).not_to be_valid
      expect(relationship.errors[:related_dataset]).to include("belongs to another organization")
    end

    it "derives the organization from the dataset, ignoring a forged organization" do
      other = create(:organization)

      relationship = build(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                           organization: other)
      relationship.valid?

      expect(relationship.organization_id).to eq(organization.id)
      expect(relationship).to be_valid
    end

    it "rejects a cross-tenant relationship at the database level (composite FK)" do
      foreign = create(:dataset, :with_items_schema)

      relationship = build(:dataset_relationship, dataset: dataset, related_dataset: foreign)
      # save(validate: false) skips validations and callbacks, so the
      # derived organization is set explicitly; the composite FK is what
      # must reject the row.
      relationship.organization_id = dataset.organization_id

      expect { relationship.save(validate: false) }
        .to raise_error(ActiveRecord::InvalidForeignKey)
    end
  end

  describe "endpoint rules (plan §7.3: no self-referential invalid graphs)" do
    it "rejects a self-referential relationship" do
      relationship = build(:dataset_relationship, dataset: dataset, related_dataset: dataset)

      expect(relationship).not_to be_valid
      expect(relationship.errors[:related_dataset]).to include("cannot be the dataset itself")
    end
  end

  describe "key validation (S-03 AC 2, plan §18.4)" do
    it "rejects a source key that does not exist in the source schema" do
      relationship = build(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                           source_key: "no_such_field")

      expect(relationship).not_to be_valid
      expect(relationship.errors[:source_key].join).to include("no_such_field")
    end

    it "rejects a target key that does not exist in the target schema" do
      relationship = build(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                           target_key: "no_such_field")

      expect(relationship).not_to be_valid
      expect(relationship.errors[:target_key].join).to include("no_such_field")
    end

    it "rejects keys whose types are not compatible for an equality join" do
      text_key = create(:dataset, :with_schema, organization: organization,
                                                schema_columns: [ { "name" => "id", "type" => "text", "nullable" => false } ])

      relationship = build(:dataset_relationship, dataset: dataset, related_dataset: text_key)

      expect(relationship).not_to be_valid
      expect(relationship.errors[:source_key].join).to include("not type-compatible")
    end

    it "accepts keys of the same type family across datasets" do
      wide_key = create(:dataset, :with_schema, organization: organization,
                                                schema_columns: [ { "name" => "id", "type" => "bigint", "nullable" => false } ])

      expect(build(:dataset_relationship, dataset: dataset, related_dataset: wide_key)).to be_valid
    end

    it "rejects keys that are not plain identifiers" do
      relationship = build(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                           source_key: "id; DROP TABLE datasets")

      expect(relationship).not_to be_valid
      expect(relationship.errors[:source_key]).to include("is invalid")
    end
  end

  describe "graph rules (S-03: ambiguity and cycles)" do
    it "rejects a second active relationship between the same dataset pair" do
      create(:dataset_relationship, dataset: dataset, related_dataset: related_dataset)

      duplicate = build(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                        source_key: "name", target_key: "name")

      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:base].join).to include("more than one active relationship")
    end

    it "allows a second relationship between the same pair once the first is inactive" do
      create(:dataset_relationship, dataset: dataset, related_dataset: related_dataset, status: "inactive")

      expect(build(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                   source_key: "name", target_key: "name")).to be_valid
    end

    it "enforces the single-active-path rule at the database level (partial unique index)" do
      create(:dataset_relationship, dataset: dataset, related_dataset: related_dataset)

      duplicate = build(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                        source_key: "name", target_key: "name")
      duplicate.organization_id = organization.id

      expect { duplicate.save(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "rejects a relationship that would close a two-dataset cycle" do
      create(:dataset_relationship, dataset: dataset, related_dataset: related_dataset)

      closing = build(:dataset_relationship, dataset: related_dataset, related_dataset: dataset)

      expect(closing).not_to be_valid
      expect(closing.errors[:base].join).to include("cycle")
    end

    it "rejects a relationship that would close a three-dataset cycle" do
      third = create(:dataset, :with_items_schema, organization: organization)
      create(:dataset_relationship, dataset: dataset, related_dataset: related_dataset)
      create(:dataset_relationship, dataset: related_dataset, related_dataset: third)

      closing = build(:dataset_relationship, dataset: third, related_dataset: dataset)

      expect(closing).not_to be_valid
      expect(closing.errors[:base].join).to include("cycle")
    end
  end

  describe "fan-out rule (S-03 AC 4, recorded rule)" do
    # Recorded rule: a relationship that would fan out the base dataset's
    # rows is accepted at modeling time but flagged by
    # DataModeling::RelationshipResolver.fans_out?, and the join planner
    # refuses such plans — the MVP has no aggregation-aware join rewriting,
    # so a fan-out join would silently inflate SUM/COUNT aggregates.
    it "accepts a one_to_many relationship but flags it as fan-out capable" do
      relationship = create(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                            cardinality: "one_to_many")

      expect(relationship).to be_persisted
      expect(DataModeling::RelationshipResolver.fans_out?(relationship, relationship.dataset_id)).to be(true)
    end

    it "refuses the fan-out join in the documented join pattern" do
      relationship = create(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                            cardinality: "one_to_many")

      expect do
        DataModeling::RelationshipResolver.new([ relationship ])
          .join_plan_for(relationship.dataset_id, relationship.related_dataset_id)
      end.to raise_error(DataModeling::RelationshipResolver::FanOutError, /fan out/)
    end

    it "does not flag a many_to_one join from the base dataset" do
      relationship = create(:dataset_relationship, dataset: dataset, related_dataset: related_dataset)

      expect(DataModeling::RelationshipResolver.fans_out?(relationship, relationship.dataset_id)).to be(false)
    end
  end
end
