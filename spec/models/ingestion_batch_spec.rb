require "rails_helper"

RSpec.describe IngestionBatch, type: :model do
  describe "defaults and tenant invariant" do
    it "starts pending with zeroed counters and no timestamps" do
      batch = create(:ingestion_batch)

      expect(batch.reload).to have_attributes(
        status: "pending", started_at: nil, completed_at: nil,
        source_cursor: {}, records_read: 0, records_written: 0, records_rejected: 0,
        checksum: nil, error_details: {}
      )
    end

    it "mirrors the organization of its data source" do
      source = create(:data_source)
      table = create(:data_table, data_source: source)
      batch = create(:ingestion_batch, data_source: source, data_table: table, organization: create(:organization))

      expect(batch.reload.organization_id).to eq(source.organization_id)
    end
  end

  describe "source consistency" do
    it "rejects a data table of another data source" do
      batch = build(:ingestion_batch, data_table: create(:data_table))

      expect(batch).not_to be_valid
      expect(batch.errors[:data_table]).to be_present
    end

    it "rejects a sync job of another data source" do
      batch = build(:ingestion_batch, sync_job: create(:sync_job))

      expect(batch).not_to be_valid
      expect(batch.errors[:sync_job]).to be_present
    end
  end

  describe "error details sanitization (AC 4)" do
    it "redacts secrets recursively, including the source's credential values" do
      source = create(:data_source)
      batch = create(:ingestion_batch, data_source: source, error_details: {
        "message" => "extract failed for postgres://bi_reader:s3cr3t-pw@db/x",
        "context" => { "query" => "password=s3cr3t-pw", "rows" => 25 },
        "stack" => [ "line 1 password=s3cr3t-pw" ]
      })

      details = batch.reload.error_details
      expect(details.to_json).not_to include("s3cr3t-pw")
      expect(details["message"]).to include("extract failed")
      expect(details["context"]["rows"]).to eq(25)
    end

    it "leaves clean details untouched" do
      batch = create(:ingestion_batch, error_details: { "message" => "connection refused" })

      expect(batch.reload.error_details).to eq({ "message" => "connection refused" })
    end
  end

  describe "state machine (AC 2)" do
    it "start! moves pending to running and stamps started_at" do
      batch = create(:ingestion_batch)

      expect { batch.start! }.to change { batch.reload.status }.from("pending").to("running")

      expect(batch.reload.started_at).to be_present
      expect(batch.reload.completed_at).to be_nil
    end

    it "running to a terminal status sets completed_at" do
      batch = create(:ingestion_batch)
      batch.start!

      batch.transition_to!(:succeeded)

      expect(batch.reload).to have_attributes(status: "succeeded", completed_at: be_present)
    end

    it "raises on invalid transitions" do
      batch = create(:ingestion_batch)

      expect { batch.transition_to!(:succeeded) }.to raise_error(SyncLifecycle::InvalidTransitionError)

      batch.start!
      expect { batch.transition_to!(:pending) }.to raise_error(SyncLifecycle::InvalidTransitionError)

      batch.transition_to!(:cancelled)
      expect { batch.transition_to!(:running) }.to raise_error(SyncLifecycle::InvalidTransitionError)
      expect(batch.reload.status).to eq("cancelled")
    end

    it "rejects completed_at on a non-terminal record" do
      batch = build(:ingestion_batch, status: "running", completed_at: Time.current)

      expect(batch).not_to be_valid
      expect(batch.errors[:completed_at]).to be_present
    end
  end

  describe "counters and cursor (AC 3)" do
    it "updates and persists counters, cursor and checksum" do
      batch = create(:ingestion_batch)
      batch.start!

      batch.update!(records_read: 50, records_written: 48, records_rejected: 2,
                    source_cursor: { "column" => "id", "value" => 50 }, checksum: "abc123")
      batch.transition_to!(:succeeded)

      expect(batch.reload).to have_attributes(
        records_read: 50, records_written: 48, records_rejected: 2,
        source_cursor: { "column" => "id", "value" => 50 }, checksum: "abc123"
      )
    end
  end

  describe "active-sync lock (AC 1)" do
    it "rejects a second batch of the same table while one is active (DB level)" do
      batch = create(:ingestion_batch).start!

      expect do
        create(:ingestion_batch, data_source: batch.data_source,
                                 data_table: batch.data_table, sync_job: batch.sync_job)
      end.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "allows a new batch after the previous one reached a terminal state" do
      batch = create(:ingestion_batch).start!.transition_to!(:succeeded)

      expect do
        create(:ingestion_batch, data_source: batch.data_source,
                                 data_table: batch.data_table, sync_job: batch.sync_job)
      end.not_to raise_error
    end

    it "allows concurrent batches of different tables in the same sync job" do
      batch = create(:ingestion_batch)
      other_table = create(:data_table, data_source: batch.data_source)

      expect do
        create(:ingestion_batch, data_source: batch.data_source,
                                 data_table: other_table, sync_job: batch.sync_job)
      end.not_to raise_error
    end
  end

  # The partial unique index is the authoritative lock; this group runs
  # without transactional fixtures so two real connections race.
  describe "concurrent sync lock (AC 1: two threads, one wins)", use_transactional_tests: false do
    after do
      described_class.unscoped.delete_all
      SyncJob.unscoped.delete_all
      DataTable.unscoped.delete_all
      DataSource.unscoped.delete_all
      Organization.unscoped.delete_all
    end

    it "lets exactly one of two concurrent batches for the same table win" do
      source = create(:data_source)
      table = create(:data_table, data_source: source)
      job = create(:sync_job, data_source: source)

      created = []
      threads = 2.times.map do
        Thread.new do
          begin
            created << described_class.create!(data_source: source, data_table: table, sync_job: job)
          rescue ActiveRecord::RecordNotUnique
            nil
          end
        end
      end
      threads.each(&:join)

      expect(created.length).to eq(1)
      expect(described_class.where(data_table_id: table.id).count).to eq(1)
    end
  end
end
