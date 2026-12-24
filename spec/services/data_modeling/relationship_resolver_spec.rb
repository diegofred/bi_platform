require "rails_helper"

RSpec.describe DataModeling::RelationshipResolver do
  let(:organization) { create(:organization) }

  # Each helper relationship gets its own dataset pair, so several
  # cardinalities can coexist without tripping the single-active-path rule.
  def relationship(cardinality, source: nil, target: nil)
    source ||= create(:dataset, :with_items_schema, organization: organization)
    target ||= create(:dataset, :with_items_schema, organization: organization)
    create(:dataset_relationship, dataset: source, related_dataset: target, cardinality: cardinality)
  end

  describe ".keys_type_compatible? (S-03 AC 2)" do
    it "accepts keys of the same type family" do
      expect(described_class.keys_type_compatible?("integer", "bigint")).to be(true)
      expect(described_class.keys_type_compatible?("text", "character varying")).to be(true)
      expect(described_class.keys_type_compatible?("timestamp without time zone", "date")).to be(true)
      expect(described_class.keys_type_compatible?("boolean", "boolean")).to be(true)
    end

    it "rejects keys of different families" do
      expect(described_class.keys_type_compatible?("integer", "text")).to be(false)
      expect(described_class.keys_type_compatible?("text", "integer")).to be(false)
      expect(described_class.keys_type_compatible?("boolean", "integer")).to be(false)
    end

    it "rejects unknown column types" do
      expect(described_class.keys_type_compatible?("integer", nil)).to be(false)
      expect(described_class.keys_type_compatible?("geometry", "geometry")).to be(false)
    end
  end

  describe ".fans_out? (recorded fan-out rule, S-03 AC 4)" do
    it "fans out for an outgoing one_to_many traversal" do
      rel = relationship("one_to_many")

      expect(described_class.fans_out?(rel, rel.dataset_id)).to be(true)
    end

    it "does not fan out for the reverse traversal of a one_to_many" do
      rel = relationship("one_to_many")

      expect(described_class.fans_out?(rel, rel.related_dataset_id)).to be(false)
    end

    it "does not fan out for an outgoing many_to_one traversal" do
      rel = relationship("many_to_one")

      expect(described_class.fans_out?(rel, rel.dataset_id)).to be(false)
    end

    it "fans out for the reverse traversal of a many_to_one" do
      rel = relationship("many_to_one")

      expect(described_class.fans_out?(rel, rel.related_dataset_id)).to be(true)
    end

    it "never fans out a one_to_one" do
      rel = relationship("one_to_one")

      expect(described_class.fans_out?(rel, rel.dataset_id)).to be(false)
      expect(described_class.fans_out?(rel, rel.related_dataset_id)).to be(false)
    end
  end

  describe "#join_plan_for" do
    it "plans an outgoing many_to_one join without fan-out" do
      rel = relationship("many_to_one")

      plan = described_class.new([ rel ]).join_plan_for(rel.dataset_id, rel.related_dataset_id)

      expect(plan[:relationship]).to eq(rel)
      expect(plan[:direction]).to eq(:outgoing)
      expect(plan[:fans_out]).to be(false)
    end

    it "plans an incoming one_to_many traversal without fan-out" do
      rel = relationship("one_to_many")

      plan = described_class.new([ rel ]).join_plan_for(rel.related_dataset_id, rel.dataset_id)

      expect(plan[:direction]).to eq(:incoming)
      expect(plan[:fans_out]).to be(false)
    end

    it "plans an outgoing one_to_one join in either direction" do
      rel = relationship("one_to_one")
      resolver = described_class.new([ rel ])

      expect(resolver.join_plan_for(rel.dataset_id, rel.related_dataset_id)[:direction]).to eq(:outgoing)
      expect(resolver.join_plan_for(rel.related_dataset_id, rel.dataset_id)[:direction]).to eq(:incoming)
    end

    it "refuses an outgoing one_to_many join per the recorded fan-out rule" do
      rel = relationship("one_to_many")

      expect { described_class.new([ rel ]).join_plan_for(rel.dataset_id, rel.related_dataset_id) }
        .to raise_error(described_class::FanOutError, /fan out/)
    end

    it "refuses the reverse traversal of a many_to_one per the recorded fan-out rule" do
      rel = relationship("many_to_one")

      expect { described_class.new([ rel ]).join_plan_for(rel.related_dataset_id, rel.dataset_id) }
        .to raise_error(described_class::FanOutError, /fan out/)
    end

    it "raises for an unrelatable pair" do
      rel = relationship("many_to_one")
      stranger = create(:dataset, :with_items_schema, organization: organization)

      expect { described_class.new([ rel ]).join_plan_for(stranger.id, rel.related_dataset_id) }
        .to raise_error(described_class::UnrelatableError)
    end

    it "refuses an ambiguous join (defensive: the model and its partial index prevent duplicates)" do
      rel = relationship("many_to_one")

      expect { described_class.new([ rel, rel ]).join_plan_for(rel.dataset_id, rel.related_dataset_id) }
        .to raise_error(described_class::AmbiguousPathError)
    end
  end

  describe "#graph_errors" do
    it "accepts an acyclic graph" do
      a_to_b = relationship("many_to_one")
      b_to_c = relationship("many_to_one", source: a_to_b.related_dataset)

      expect(described_class.new([ a_to_b, b_to_c ]).graph_errors).to be_empty
    end

    it "reports a two-dataset cycle" do
      a_to_b = relationship("many_to_one")
      # The model rejects the closing edge, so it is built unsaved with the
      # persisted endpoints to exercise the resolver's graph check directly.
      closing = build(:dataset_relationship, dataset: a_to_b.related_dataset, related_dataset: a_to_b.dataset)

      expect(described_class.new([ a_to_b, closing ]).graph_errors.join).to include("cycle")
    end

    it "reports a three-dataset cycle" do
      a_to_b = relationship("many_to_one")
      b_to_c = relationship("many_to_one", source: a_to_b.related_dataset)
      closing = build(:dataset_relationship, dataset: b_to_c.related_dataset, related_dataset: a_to_b.dataset)

      expect(described_class.new([ a_to_b, b_to_c, closing ]).graph_errors.join).to include("cycle")
    end

    it "reports more than one active relationship between the same pair" do
      rel = relationship("many_to_one")
      duplicate = build(:dataset_relationship, dataset: rel.dataset, related_dataset: rel.related_dataset,
                        source_key: "name", target_key: "name")

      expect(described_class.new([ rel, duplicate ]).graph_errors.join)
        .to include("more than one active relationship")
    end
  end
end
