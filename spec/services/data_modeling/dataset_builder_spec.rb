require "rails_helper"

RSpec.describe DataModeling::DatasetBuilder do
  let(:organization) { create(:organization) }
  let(:source) do
    create(:data_source, organization: organization, adapter_type: "postgresql",
                         configuration: ConnectorTestDatabase.reader_configuration,
                         credentials: ConnectorTestDatabase.reader_credentials)
  end
  let(:data_table) do
    create(:data_table, organization: organization, data_source: source, table_name: "connector_items",
                        columns_metadata: item_columns, selected_for_ingestion: true)
  end
  let(:dataset) do
    create(:dataset, organization: organization, definition: { "source_tables" => [ data_table.id ] })
  end

  # Not memoized: the builder is stateless per call.
  def builder
    described_class.new(dataset)
  end

  before { ConnectorTestDatabase.reset }

  def item_columns
    [
      { "name" => "id", "type" => "integer", "nullable" => false },
      { "name" => "name", "type" => "text", "nullable" => false },
      { "name" => "amount", "type" => "integer", "nullable" => false },
      { "name" => "updated_at", "type" => "timestamp without time zone", "nullable" => false }
    ]
  end

  def ingest_table!(table)
    sync_job = create(:sync_job, data_source: source).start!
    batch = create(:ingestion_batch, data_source: source, data_table: table, sync_job: sync_job)
    IngestDataTableJob.perform_now(batch.id)
    NormalizeIngestionBatchJob.perform_now(batch.id)
    batch.reload
  end

  def table_row_count(qualified_name)
    ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM #{Ingestion::SchemaManager.quoted_table_name(qualified_name)}"
    ).to_i
  end

  def dataset_columns
    ActiveRecord::Base.connection.columns(described_class_table_name)
  end

  def described_class_table_name
    Ingestion::SchemaManager.validate_qualified_name!("analytics.ds#{dataset.id}")
  end

  def materialization_event
    dataset.dataset_materializations.order(:id).last
  end
  describe "#materialize! over a synced source table (AC 1)" do
    it "publishes a typed analytics table matching the version snapshot" do
      ingest_table!(data_table)

      expect(builder.materialize!).to eq(described_class_table_name)

      expect(table_row_count(described_class_table_name)).to eq(ConnectorTestDatabase::ITEM_COUNT)
      names = dataset_columns.map(&:name)
      expect(names).to contain_exactly("id", "name", "amount", "updated_at")
      types = dataset_columns.index_by(&:name).transform_values(&:type)
      expect(types["id"]).to eq(:integer)
      expect(types["name"]).to eq(:text)
      expect(types["amount"]).to eq(:integer)
      expect(types["updated_at"]).to eq(:datetime)

      expect(dataset.reload.status).to eq("active")
      expect(materialization_event).to be_succeeded
      expect(materialization_event.records_written).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(materialization_event.completed_at).to be_present
    end

    it "leaves no staging table behind" do
      ingest_table!(data_table)
      builder.materialize!

      staging = "staging.ds#{dataset.id}_v#{dataset.current_version}"
      expect(Ingestion::SchemaManager.table_exists?(staging)).to be(false)
    end

    it "is idempotent: re-materializing produces the same content (AC 2)" do
      ingest_table!(data_table)
      builder.materialize!
      builder.materialize!

      expect(table_row_count(described_class_table_name)).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(dataset.dataset_materializations.where(status: "succeeded").count).to eq(2)
    end

    it "records a running event before the build and a failed event with a safe error on failure" do
      ingest_table!(data_table)
      ActiveRecord::Base.connection.execute(
        "DROP TABLE #{Ingestion::SchemaManager.quoted_table_name(Ingestion::SchemaManager.analytics_table_name(data_table))}"
      )

      expect { builder.materialize! }
        .to raise_error(described_class::BuildError, /has not been ingested yet/)

      expect(materialization_event).to be_failed
      expect(materialization_event.error).to include("has not been ingested yet")
      expect(materialization_event.completed_at).to be_present
      # The dataset was never materialized, so it is not marked active.
      expect(dataset.reload.status).to eq("draft")
    end

    it "keeps the previous analytics content when the source analytics table disappears (plan §19.2 case 5)" do
      ingest_table!(data_table)
      builder.materialize!
      expect(table_row_count(described_class_table_name)).to eq(ConnectorTestDatabase::ITEM_COUNT)

      ActiveRecord::Base.connection.execute(
        "DROP TABLE #{Ingestion::SchemaManager.quoted_table_name(Ingestion::SchemaManager.analytics_table_name(data_table))}"
      )
      expect { builder.materialize! }.to raise_error(described_class::BuildError)

      expect(table_row_count(described_class_table_name)).to eq(ConnectorTestDatabase::ITEM_COUNT)
      expect(materialization_event).to be_failed
      expect(dataset.reload.status).to eq("active")
    end

    it "fails safely for a dataset without a version" do
      dataset.dataset_versions.delete_all
      dataset.update_column(:current_version, 0)

      expect { builder.materialize! }
        .to raise_error(described_class::BuildError, /no version to materialize/)
    end

    it "refuses to materialize a view dataset" do
      dataset.update!(materialization_strategy: "view")

      expect { builder.materialize! }
        .to raise_error(described_class::BuildError, /queried live/)
    end

    it "fails safely for a snapshot referencing another organization's table" do
      other_table = create(:data_table, table_name: "foreign_items")
      dataset.dataset_versions.create!(
        organization: dataset.organization, dataset: dataset, version: 2,
        definition_snapshot: dataset.definition,
        schema_snapshot: { "tables" => [ { "id" => other_table.id, "name" => "foreign_items",
                                           "columns" => item_columns } ] }
      )
      dataset.update_column(:current_version, 2)

      expect { builder.materialize! }
        .to raise_error(described_class::BuildError, /has not been ingested yet/)
    end
  end

  describe "multi-source datasets (recorded join rule)" do
    let(:lookup_table) do
      create(:data_table, organization: organization, data_source: source, table_name: "connector_labels",
                          columns_metadata: [
                            { "name" => "item_id", "type" => "integer", "nullable" => false },
                            { "name" => "label", "type" => "text", "nullable" => false }
                          ])
    end
    let(:dataset) do
      create(:dataset, organization: organization,
                       definition: { "source_tables" => [ data_table.id, lookup_table.id ] })
    end

    # Memoized by hand (not a let) to keep the group's memoized helpers
    # within the RSpec/MultipleMemoizedHelpers budget.
    def related_dataset
      @related_dataset ||= create(:dataset, organization: organization,
                                            definition: { "source_tables" => [ lookup_table.id ] })
    end

    def hand_publish_lookup_table!
      # The lookup table's analytics content is published directly (the
      # builder reads the analytics layer, not the source): 25 rows keyed to
      # the items' ids.
      Ingestion::SchemaManager.ensure_schemas!
      target = Ingestion::SchemaManager.analytics_table_name(lookup_table)
      ActiveRecord::Base.connection.execute(<<~SQL)
        CREATE TABLE #{Ingestion::SchemaManager.quoted_table_name(target)} (
          item_id integer NOT NULL,
          label text NOT NULL
        )
      SQL
      ConnectorTestDatabase::ITEM_COUNT.times do |i|
        ActiveRecord::Base.connection.execute(
          "INSERT INTO #{Ingestion::SchemaManager.quoted_table_name(target)} VALUES (#{i + 1}, 'label #{i + 1}')"
        )
      end
    end

    before do
      ingest_table!(data_table)
      hand_publish_lookup_table!
    end

    it "joins the source tables along a validated relationship" do
      create(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                                    cardinality: "many_to_one", source_key: "id", target_key: "item_id")

      builder.materialize!

      expect(table_row_count(described_class_table_name)).to eq(ConnectorTestDatabase::ITEM_COUNT)
      labels = ActiveRecord::Base.connection.select_values(
        "SELECT label FROM #{Ingestion::SchemaManager.quoted_table_name(described_class_table_name)} ORDER BY id"
      )
      expect(labels).to include("label 1")
    end

    it "refuses a join that would fan out the base table's rows (recorded S-03 rule)" do
      create(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                                    cardinality: "one_to_many", source_key: "id", target_key: "item_id")

      expect { builder.materialize! }
        .to raise_error(described_class::BuildError, /no validated relationship joins source table/)
    end

    it "refuses a join whose keys are not type-compatible" do
      # The relationship model itself rejects incompatible keys, so this
      # candidate reaches the builder only through a write that skipped
      # validation — the builder must still refuse it.
      build(:dataset_relationship, organization: organization, dataset: dataset,
                                   related_dataset: related_dataset, cardinality: "many_to_one",
                                   source_key: "name", target_key: "item_id")
        .save!(validate: false)

      expect { builder.materialize! }
        .to raise_error(described_class::BuildError, /no validated relationship joins source table/)
    end

    it "refuses an ambiguous join (two relationships connecting the same tables)" do
      second_left = create(:dataset, organization: organization,
                                     definition: { "source_tables" => [ data_table.id ] })
      second_right = create(:dataset, organization: organization,
                                      definition: { "source_tables" => [ lookup_table.id ] })
      create(:dataset_relationship, dataset: dataset, related_dataset: related_dataset,
                                    cardinality: "many_to_one", source_key: "id", target_key: "item_id")
      create(:dataset_relationship, dataset: second_left, related_dataset: second_right,
                                    cardinality: "many_to_one", source_key: "id", target_key: "item_id")

      expect { builder.materialize! }
        .to raise_error(described_class::BuildError, /is ambiguous/)
    end

    it "refuses duplicate field names across source tables" do
      second_items = create(:data_table, organization: organization, data_source: source,
                                         table_name: "connector_items_copy", columns_metadata: item_columns)
      Ingestion::SchemaManager.ensure_schemas!
      target = Ingestion::SchemaManager.analytics_table_name(second_items)
      ActiveRecord::Base.connection.execute(
        "CREATE TABLE #{Ingestion::SchemaManager.quoted_table_name(target)} (id integer NOT NULL, " \
        "name text NOT NULL, amount integer NOT NULL, updated_at timestamp NOT NULL)"
      )
      dataset.update!(definition: { "source_tables" => [ data_table.id, second_items.id ] })

      expect { builder.materialize! }
        .to raise_error(described_class::BuildError, /ambiguous/)
    end
  end

  describe "atomic swap under a concurrent reader (AC 2)", use_transactional_tests: false do
    self.use_transactional_tests = false

    after do
      %w[raw staging analytics].each do |schema|
        ActiveRecord::Base.connection.execute("DROP SCHEMA IF EXISTS #{schema} CASCADE")
      end
      DatasetMaterialization.unscoped.delete_all
      DatasetVersion.unscoped.delete_all
      DatasetRelationship.unscoped.delete_all
      Dataset.unscoped.delete_all
      IngestionBatch.unscoped.delete_all
      SyncJob.unscoped.delete_all
      DataTable.unscoped.delete_all
      DataSource.unscoped.delete_all
      Organization.unscoped.delete_all
    end

    def reader_connection
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      PG.connect(
        host: config[:host], port: config[:port], dbname: config[:database],
        user: config[:user], password: config[:password]
      )
    end

    it "shows every concurrent read either the old or the new content, never a partial batch" do
      ingest_table!(data_table)
      builder.materialize!

      # Grow the source, re-ingest, then re-materialize while a reader polls.
      conn = PG.connect(dbname: ConnectorTestDatabase::DATABASE)
      15.times do |i|
        conn.exec_params(
          "INSERT INTO connector_items (name, amount, updated_at) VALUES ($1, $2, $3)",
          [ "extra #{i + 1}", 1000 + i, Time.utc(2026, 2, 1) ]
        )
      end
      conn.close
      ingest_table!(data_table)

      target = described_class_table_name
      counts = []
      read_errors = []
      done = false
      reader = Thread.new do
        conn = reader_connection
        begin
          until done
            begin
              counts << conn.exec("SELECT count(*) AS c FROM #{target}").first["c"].to_i
            rescue PG::Error => e
              read_errors << { after_reads: counts.length, message: e.message }
            end
          end
        ensure
          conn.close
        end
      end

      sleep 0.1
      builder.materialize!
      done = true
      reader.join

      expect(read_errors).to be_empty
      expect(counts).not_to be_empty
      expect(counts.uniq).to all(be_in([ ConnectorTestDatabase::ITEM_COUNT,
                                         ConnectorTestDatabase::ITEM_COUNT + 15 ]))
      expect(table_row_count(target)).to eq(ConnectorTestDatabase::ITEM_COUNT + 15)
    end
  end
end
