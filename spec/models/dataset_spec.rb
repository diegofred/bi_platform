require "rails_helper"

RSpec.describe Dataset, type: :model do
  describe "validations" do
    it "requires a name and generates a URL-safe slug" do
      dataset = create(:dataset, name: "Sales Analytics", slug: nil)

      expect(dataset).to be_valid
      expect(dataset.slug).to eq("sales-analytics")
    end

    it "uniquifies the slug within the organization" do
      organization = create(:organization)
      create(:dataset, organization: organization, name: "Sales")
      second = create(:dataset, organization: organization, name: "Sales")

      expect(second.slug).to eq("sales-2")
    end

    it "accepts the same slug in two organizations" do
      organization = create(:organization)
      create(:dataset, organization: organization, name: "Sales")
      other = build(:dataset, name: "Sales", slug: nil)

      expect(other).to be_valid
    end

    it "rejects a non-object definition" do
      expect(build(:dataset, definition: "not an object")).not_to be_valid
    end

    it "rejects a malformed source_tables list" do
      expect(build(:dataset, definition: { "source_tables" => "nope" })).not_to be_valid
      expect(build(:dataset, definition: { "source_tables" => [ "id; DROP TABLE x" ] })).not_to be_valid
    end
  end

  describe "definition tenant validation (S-01 AC 3)" do
    let(:organization) { create(:organization) }
    let(:table) { create(:data_table, data_source: create(:data_source, organization: organization)) }

    it "accepts a definition referencing a table of the same organization" do
      dataset = build(:dataset, organization: organization, definition: { "source_tables" => [ table.id ] })

      expect(dataset).to be_valid
    end

    it "rejects a definition referencing another organization's table" do
      foreign_table = create(:data_table)
      dataset = build(:dataset, organization: organization, definition: { "source_tables" => [ foreign_table.id ] })

      expect(dataset).not_to be_valid
      expect(dataset.errors[:definition]).to include("references a table outside this organization")
    end

    it "rejects a definition referencing a nonexistent table id" do
      dataset = build(:dataset, organization: organization, definition: { "source_tables" => [ 999_999 ] })

      expect(dataset).not_to be_valid
    end
  end

  describe "versioning (S-01 AC 1 and AC 2)" do
    let(:organization) { create(:organization) }
    # The DataTable factory mirrors its source's organization, so the source
    # must belong to the same organization the dataset will reference.
    let(:table) do
      create(:data_table, data_source: create(:data_source, organization: organization),
                          table_name: "connector_items")
    end
    let(:user) { create(:user) }

    it "records version 1 with a definition snapshot on create" do
      dataset = described_class.create!(
        organization: organization, name: "Sales", created_by: user,
        definition: { "source_tables" => [ table.id ] }
      )

      expect(dataset.current_version).to eq(1)
      expect(dataset.dataset_versions.count).to eq(1)
      version = dataset.dataset_versions.find_by(version: 1)
      expect(version.definition_snapshot).to eq("source_tables" => [ table.id ])
      expect(version.created_by).to eq(user)
    end

    it "appends a new immutable version on a definition change and leaves old ones unchanged" do
      dataset = create(:dataset, organization: organization, definition: { "source_tables" => [ table.id ] })
      original = dataset.dataset_versions.find_by(version: 1).attributes

      dataset.update!(definition: { "source_tables" => [ table.id ], "note" => "changed" })

      expect(dataset.reload.current_version).to eq(2)
      expect(dataset.dataset_versions.count).to eq(2)
      expect(dataset.dataset_versions.find_by(version: 1).attributes).to eq(original)
      expect(dataset.dataset_versions.find_by(version: 2).definition_snapshot)
        .to eq("source_tables" => [ table.id ], "note" => "changed")
    end

    it "does not version unrelated attribute changes" do
      dataset = create(:dataset, organization: organization)

      expect { dataset.update!(description: "renamed only") }
        .not_to change { dataset.reload.current_version }.from(1)
      expect(dataset.dataset_versions.count).to eq(1)
    end

    it "snapshots the referenced tables' columns into schema_snapshot" do
      table.update!(columns_metadata: [ { "name" => "id", "type" => "integer", "nullable" => false } ])
      dataset = described_class.create!(organization: organization, name: "Sales",
                                        definition: { "source_tables" => [ table.id ] })

      expect(dataset.dataset_versions.find_by(version: 1).schema_snapshot)
        .to eq("tables" => [ { "id" => table.id, "name" => "connector_items",
                               "columns" => [ { "name" => "id", "type" => "integer", "nullable" => false } ] } ])
    end

    it "rolls the whole change back when the version cannot be written" do
      dataset = create(:dataset, organization: organization, definition: {})
      # Force a version conflict on the next append (unique index on
      # dataset_id + version), simulating a concurrent writer.
      create(:dataset_version, dataset: dataset, organization: organization, version: 2)

      dataset.definition = { "source_tables" => [ table.id ] }
      expect { dataset.save! }.to raise_error(ActiveRecord::RecordNotUnique)

      expect(dataset.reload.definition).to eq({})
      expect(dataset.current_version).to eq(1)
    end
  end

  describe "immutability of versions" do
    it "refuses to update a persisted version" do
      version = create(:dataset_version)

      expect { version.update!(definition_snapshot: { "hacked" => true }) }
        .to raise_error(ActiveRecord::ReadOnlyRecord)
    end
  end

  describe "enums" do
    it "defaults to the materialized_table strategy and draft status (S-04 recorded default)" do
      dataset = create(:dataset)

      expect(dataset).to be_materialized_table
      expect(dataset).to be_draft
    end

    it "rejects unknown strategy and status values" do
      expect(build(:dataset, materialization_strategy: "jsonb_everything")).not_to be_valid
      expect(build(:dataset, status: "exploded")).not_to be_valid
    end
  end

  describe "#source_tables" do
    it "resolves only the organization's tables named in the definition" do
      organization = create(:organization)
      own = create(:data_table, data_source: create(:data_source, organization: organization),
                                table_name: "own_items")
      foreign = create(:data_table, table_name: "foreign_items")
      # Built, not persisted: the definition validation rejects foreign ids
      # outright, so this exercises the resolution filter as defense in depth.
      dataset = build(:dataset, organization: organization,
                                definition: { "source_tables" => [ own.id, foreign.id ] })

      expect(dataset.source_tables).to contain_exactly(own)
    end
  end

  describe "staleness on definition change (S-04 AC 3)" do
    let(:organization) { create(:organization) }
    let(:table) do
      create(:data_table, data_source: create(:data_source, organization: organization),
                          table_name: "connector_items")
    end

    it "marks an active dataset stale when its definition changes" do
      dataset = create(:dataset, organization: organization, definition: { "source_tables" => [ table.id ] })
      dataset.update_column(:status, "active")

      expect { dataset.update!(definition: { "source_tables" => [], "note" => "changed" }) }
        .to change { dataset.reload.status }.from("active").to("stale")
      expect(dataset.current_version).to eq(2)
    end

    it "keeps a never-materialized dataset draft when its definition changes" do
      dataset = create(:dataset, organization: organization, definition: { "source_tables" => [ table.id ] })

      expect { dataset.update!(definition: { "source_tables" => [] }) }
        .not_to change { dataset.reload.status }.from("draft")
    end

    it "does not change the status on unrelated attribute updates" do
      dataset = create(:dataset, organization: organization)
      dataset.update_column(:status, "active")

      expect { dataset.update!(description: "text only") }
        .not_to change { dataset.reload.status }.from("active")
    end
  end
end
