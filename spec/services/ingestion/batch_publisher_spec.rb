require "rails_helper"

RSpec.describe Ingestion::BatchPublisher do
  let(:data_source) { create(:data_source) }
  let(:data_table) do
    create(:data_table, data_source: data_source, columns_metadata: columns_metadata)
  end
  let(:columns_metadata) do
    [
      { "name" => "id", "type" => "integer", "nullable" => false },
      { "name" => "name", "type" => "text", "nullable" => true }
    ]
  end
  let(:batch) { create(:ingestion_batch, data_source: data_source, data_table: data_table).start! }
  let(:publisher) { described_class.new(batch) }

  def staged_row_count(qualified_name)
    ActiveRecord::Base.connection.select_value("SELECT count(*) FROM #{qualified_name}").to_i
  end

  # Creates the staging table, loads the rows and persists the observed
  # counters on the batch, mimicking what the I-04 pipeline does between
  # staging and publication.
  def stage!(rows)
    Ingestion::SchemaManager.create_staging_table(batch)
    counts = publisher.stage_rows(rows)
    batch.update!(
      records_read: rows.size,
      records_written: counts[:written],
      records_rejected: counts[:rejected]
    )
    counts
  end

  describe "#stage_rows (AC 2)" do
    before { Ingestion::SchemaManager.create_staging_table(batch) }

    it "writes type-valid rows and reports the count" do
      counts = publisher.stage_rows([
        { "id" => 1, "name" => "one" },
        { "id" => 2, "name" => nil }
      ])

      expect(counts).to eq(written: 2, rejected: 0)
      expect(staged_row_count(Ingestion::SchemaManager.staging_table_name(batch))).to eq(2)
    end

    it "counts a type-invalid row as rejected instead of writing it" do
      counts = publisher.stage_rows([
        { "id" => 1, "name" => "one" },
        { "id" => "not-an-integer", "name" => "bad" },
        { "id" => 3, "name" => "three" }
      ])

      expect(counts).to eq(written: 2, rejected: 1)
      expect(staged_row_count(Ingestion::SchemaManager.staging_table_name(batch))).to eq(2)
      names = ActiveRecord::Base.connection.select_values(
        "SELECT name FROM #{Ingestion::SchemaManager.staging_table_name(batch)} ORDER BY id"
      )
      expect(names).to eq(%w[one three])
    end

    it "rejects a row with an unknown column without aborting the load" do
      counts = publisher.stage_rows([
        { "id" => 1, "name" => "one" },
        { "id" => 2, "name" => "two", "hacker_column" => "x" }
      ])

      expect(counts).to eq(written: 1, rejected: 1)
    end

    it "returns zero counts for an empty row set" do
      expect(publisher.stage_rows([])).to eq(written: 0, rejected: 0)
    end

    it "raises a safe error when the staging table does not exist" do
      missing = described_class.new(create(:ingestion_batch).start!)

      expect { missing.stage_rows([ { "id" => 1 } ]) }
        .to raise_error(Ingestion::BatchPublisher::PublicationError, /staging table/)
    end
  end

  describe "#publish! (AC 3/AC 4)" do
    it "publishes the staged content into the analytics table and drops staging" do
      stage!([ { "id" => 1, "name" => "one" }, { "id" => 2, "name" => "two" } ])
      target = Ingestion::SchemaManager.analytics_table_name(data_table)

      published = publisher.publish!

      expect(published).to eq(target)
      expect(staged_row_count(target)).to eq(2)
      expect(Ingestion::SchemaManager.table_exists?(Ingestion::SchemaManager.staging_table_name(batch)))
        .to be(false)
    end

    it "replaces the previous analytics content on a second publish" do
      stage!([ { "id" => 1, "name" => "one" } ])
      publisher.publish!
      stage!([ { "id" => 1, "name" => "one" }, { "id" => 2, "name" => "two" } ])

      publisher.publish!

      expect(staged_row_count(Ingestion::SchemaManager.analytics_table_name(data_table))).to eq(2)
    end

    it "creates the analytics table with the staging table's typed shape" do
      stage!([ { "id" => 1, "name" => "one" } ])
      target = Ingestion::SchemaManager.analytics_table_name(data_table)

      publisher.publish!

      columns = ActiveRecord::Base.connection.select_all(<<~SQL).to_a
        SELECT column_name, data_type, is_nullable FROM information_schema.columns
        WHERE table_schema = 'analytics' AND table_name = '#{target.split(".").last}'
        ORDER BY ordinal_position
      SQL
      expect(columns).to contain_exactly(
        hash_including("column_name" => "id", "data_type" => "integer", "is_nullable" => "NO"),
        hash_including("column_name" => "name", "data_type" => "text", "is_nullable" => "YES")
      )
    end

    it "leaves the previous analytics content intact when the swap itself fails (AC 4)" do
      stage!([ { "id" => 1, "name" => "one" } ])
      publisher.publish!
      target = Ingestion::SchemaManager.analytics_table_name(data_table)

      # A staging table whose shape no longer matches the live analytics
      # table (source schema drifted without re-publication) makes the
      # INSERT fail mid-swap; the transaction must roll back to the old
      # content, never a half-published state.
      data_table.update!(columns_metadata: columns_metadata + [ { "name" => "extra", "type" => "integer", "nullable" => true } ])
      Ingestion::SchemaManager.create_staging_table(batch)
      publisher.stage_rows([ { "id" => 2, "name" => "two", "extra" => 1 } ])
      batch.update!(records_read: 1, records_written: 1, records_rejected: 0)

      expect { publisher.publish! }.to raise_error(ActiveRecord::StatementInvalid)

      expect(staged_row_count(target)).to eq(1)
      expect(ActiveRecord::Base.connection.select_values(
        "SELECT name FROM #{target}"
      )).to eq(%w[one])
    end

    it "refuses a batch that is not running (AC 4)" do
      stage!([ { "id" => 1, "name" => "one" } ])
      batch.transition_to!(:cancelled)

      expect { publisher.publish! }
        .to raise_error(Ingestion::BatchPublisher::PublicationError, /cancelled/)
    end

    it "refuses a partial batch whose staging content does not match the counters (AC 4)" do
      stage!([ { "id" => 1, "name" => "one" } ])
      batch.update!(records_written: 5)

      expect { publisher.publish! }
        .to raise_error(Ingestion::BatchPublisher::PublicationError, /staging holds 1 rows/)
    end

    it "refuses a batch whose counters do not account for every read row (AC 4)" do
      stage!([ { "id" => 1, "name" => "one" } ])
      batch.update!(records_read: 3)

      expect { publisher.publish! }
        .to raise_error(Ingestion::BatchPublisher::PublicationError, /do not account for every read row/)
    end

    it "leaves the previous analytics table untouched when publication is refused (AC 4)" do
      stage!([ { "id" => 1, "name" => "one" } ])
      publisher.publish!
      stage!([ { "id" => 2, "name" => "two" } ])
      batch.update!(records_written: 99)

      expect { publisher.publish! }.to raise_error(Ingestion::BatchPublisher::PublicationError)

      expect(staged_row_count(Ingestion::SchemaManager.analytics_table_name(data_table))).to eq(1)
      expect(ActiveRecord::Base.connection.select_values(
        "SELECT name FROM #{Ingestion::SchemaManager.analytics_table_name(data_table)}"
      )).to eq(%w[one])
    end
  end

  # AC 3 — the swap is atomic for a concurrent reader: it sees either the
  # old or the new analytics content, never a partial batch. This runs
  # without transactional fixtures so a second real connection can read
  # committed data while the publication commits.
  describe "atomic swap under a concurrent reader (AC 3)", use_transactional_tests: false do
    # rspec-rails 8.1 decides the wrapping from this class attribute, not
    # from the group metadata above, so the opt-out has to be set here.
    self.use_transactional_tests = false

    after do
      %w[raw staging analytics].each do |schema|
        ActiveRecord::Base.connection.execute("DROP SCHEMA IF EXISTS #{schema} CASCADE")
      end
      IngestionBatch.unscoped.delete_all
      SyncJob.unscoped.delete_all
      DataTable.unscoped.delete_all
      DataSource.unscoped.delete_all
      Organization.unscoped.delete_all
    end

    def reader_connection
      config = ActiveRecord::Base.connection_db_config.configuration_hash
      PG.connect(
        host: config[:host],
        port: config[:port],
        dbname: config[:database],
        user: config[:user],
        password: config[:password]
      )
    end

    it "shows every concurrent read either the old or the new content, never a partial batch" do
      stage!((1..10).map { |i| { "id" => i, "name" => "row #{i}" } })
      publisher.publish!
      stage!((1..25).map { |i| { "id" => i, "name" => "row #{i}" } })

      target = Ingestion::SchemaManager.analytics_table_name(data_table)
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
      publisher.publish!
      done = true
      reader.join

      expect(read_errors).to be_empty
      expect(counts).not_to be_empty
      expect(counts.uniq).to all(be_in([ 10, 25 ]))
      expect(staged_row_count(target)).to eq(25)
    end
  end

  # I-05 — an incremental batch merges its window into the existing
  # analytics table by primary-key upsert instead of replacing the content.
  describe "#publish! for an incremental batch (I-05)" do
    let(:columns_metadata) do
      [
        { "name" => "id", "type" => "integer", "nullable" => false },
        { "name" => "name", "type" => "text", "nullable" => true },
        { "name" => "updated_at", "type" => "timestamp without time zone", "nullable" => false }
      ]
    end
    let(:data_table) do
      create(:data_table, data_source: data_source, columns_metadata: columns_metadata,
                          sync_strategy: "incremental",
                          sync_configuration: { "cursor_column" => "updated_at" },
                          primary_key_metadata: [ "id" ])
    end

    def analytics_rows
      ActiveRecord::Base.connection.select_all(
        "SELECT * FROM #{Ingestion::SchemaManager.analytics_table_name(data_table)} ORDER BY id"
      ).to_a
    end

    it "creates the analytics table with a unique primary-key index on the first publish" do
      stage!([ { "id" => 1, "name" => "one", "updated_at" => "2026-01-01 00:00:00" } ])
      publisher.publish!

      index_names = ActiveRecord::Base.connection.select_values(
        "SELECT indexname FROM pg_indexes WHERE tablename = 'dt#{data_table.id}'"
      )
      expect(index_names).to include("uq_dt#{data_table.id}_pk")
      expect(analytics_rows).to contain_exactly(
        include("id" => 1, "name" => "one")
      )
    end

    it "upserts a re-read window: updated rows are updated, new rows inserted, no duplicates" do
      stage!([ { "id" => 1, "name" => "one", "updated_at" => "2026-01-01 00:00:00" },
               { "id" => 2, "name" => "two", "updated_at" => "2026-01-01 00:01:00" } ])
      publisher.publish!

      stage!([ { "id" => 1, "name" => "one revised", "updated_at" => "2026-01-01 01:00:00" },
               { "id" => 3, "name" => "three", "updated_at" => "2026-01-01 01:01:00" } ])
      publisher.publish!

      rows = analytics_rows
      expect(rows.size).to eq(3)
      expect(rows.first).to include("id" => 1, "name" => "one revised")
      expect(rows.map { |row| row["id"] }).to eq([ 1, 2, 3 ])
    end

    it "is idempotent for a repeated cursor (plan §19.2 case 7)" do
      rows = [ { "id" => 1, "name" => "one", "updated_at" => "2026-01-01 00:00:00" } ]
      stage!(rows)
      publisher.publish!
      stage!(rows)
      publisher.publish!

      expect(analytics_rows.size).to eq(1)
    end

    it "refuses to publish when the data table has no primary key metadata" do
      data_table.update!(primary_key_metadata: [])
      stage!([ { "id" => 1, "name" => "one", "updated_at" => "2026-01-01 00:00:00" } ])

      expect { publisher.publish! }
        .to raise_error(Ingestion::BatchPublisher::PublicationError, /primary key/)
    end
  end
end
