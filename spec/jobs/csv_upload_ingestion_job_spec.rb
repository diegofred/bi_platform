require "rails_helper"

RSpec.describe CsvUploadIngestionJob, type: :job do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }
  let(:source) do
    create(:data_source, organization:, adapter_type: "csv", name: "Uploads",
                         configuration: {}, credentials: {})
  end
  let(:csv_content) do
    <<~CSV
      id,name,amount,updated_at
      1,item 1,10.5,2026-01-01 00:00:00
      2,item 2,20,2026-01-01 00:01:00
      3,item 3,30,2026-01-01 00:02:00
    CSV
  end

  before do
    create(:membership, organization:, user: admin, role: "admin")
    CsvUploadStore.root.mkpath
    CsvUploadStore.clear!
  end

  after { CsvUploadStore.clear! }

  def upload_file(content = csv_content)
    token = CsvUploadStore.store(StringIO.new(content))
    source.update!(
      configuration: { "file_token" => token, "original_filename" => "sales.csv",
                       "table_name" => "sales" }
    )
    token
  end

  def perform
    described_class.perform_now(organization.id, source.id, admin.id)
  end

  def run_full_pipeline
    # I-09 — the pipeline is drained through the retry chain: a failing
    # extraction dead-letters its batch instead of leaving it running; on
    # success the normalize stage runs inside the drain and the explicit
    # call below is a no-op.
    perform_enqueued_jobs { perform }
    batch = IngestionBatch.order(:id).last
    NormalizeIngestionBatchJob.perform_now(batch.id)
    batch.reload
  end

  def analytics_row_count
    table = source.data_tables.find_by(table_name: "sales")
    target = Ingestion::SchemaManager.analytics_table_name(table)
    return 0 unless Ingestion::SchemaManager.table_exists?(target)

    ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM #{Ingestion::SchemaManager.quoted_table_name(target)}"
    ).to_i
  end

  describe "end-to-end upload ingestion (I-06 AC 1)" do
    it "discovers the uploaded file, selects it and syncs it through the I-04 pipeline" do
      upload_file

      batch = run_full_pipeline

      expect(batch.status).to eq("succeeded")
      expect(batch.records_read).to eq(3)
      expect(batch.records_written).to eq(3)
      expect(batch.records_rejected).to eq(0)
      expect(analytics_row_count).to eq(3)

      # Columns are typed from the inferred metadata (AC 1).
      table = source.data_tables.find_by(table_name: "sales")
      expect(table.columns_metadata.map { |column| column.slice("name", "type") }).to contain_exactly(
        { "name" => "id", "type" => "integer" },
        { "name" => "name", "type" => "text" },
        { "name" => "amount", "type" => "numeric" },
        { "name" => "updated_at", "type" => "timestamp without time zone" }
      )
      expect(table).to be_selected_for_ingestion
      expect(source.reload.last_synced_at).to be_present
    end
  end

  describe "temp file cleanup (I-06 AC 3)" do
    it "deletes the uploaded file once the batch reaches a terminal state" do
      token = upload_file
      expect(CsvUploadStore.exists?(token)).to be(true)

      run_full_pipeline

      expect(CsvUploadStore.exists?(token)).to be(false)
    end

    it "deletes the file when the batch fails mid-extraction (row malformed after the discovery sample)" do
      # The first 100 rows parse (discovery samples them); row 101 is
      # malformed, so discovery succeeds but extraction fails the batch.
      good_rows = (1..100).map { |i| "#{i},item #{i}" }.join("\n")
      token = upload_file("id,name\n#{good_rows}\n\"unterminated\n")

      expect { run_full_pipeline }.not_to raise_error

      batch = IngestionBatch.order(:id).last
      expect(batch.status).to eq("failed")
      expect(batch.error_details["error"]).to be_present
      expect(CsvUploadStore.exists?(token)).to be(false)
    end
  end

  describe "idempotency (I-06 AC 4)" do
    it "does not duplicate analytics rows when the same file is uploaded again" do
      upload_file
      run_full_pipeline
      expect(analytics_row_count).to eq(3)

      # Re-upload: a fresh token, same table name → the full-refresh swap
      # replaces the content instead of appending.
      upload_file
      run_full_pipeline

      expect(analytics_row_count).to eq(3)
      expect(IngestionBatch.count).to eq(2)
    end
  end

  describe "server-side re-validation (T-02 rule)" do
    it "no-ops when the organization cannot be re-resolved" do
      upload_file
      allow(TenantContext).to receive(:resolve_organization!).and_raise(ActiveRecord::RecordNotFound)

      expect { perform }.not_to raise_error
      expect(SyncJob.count).to eq(0)
    end

    it "no-ops when the requesting user no longer manages the source" do
      upload_file
      analyst = create(:user)
      create(:membership, organization:, user: analyst, role: "analyst")

      expect { described_class.perform_now(organization.id, source.id, analyst.id) }
        .not_to change(SyncJob, :count)
    end

    it "records a safe failure when the file is gone before the job runs" do
      source.update!(configuration: { "file_token" => "f" * 32, "table_name" => "sales" })

      expect { perform }.not_to raise_error

      expect(SyncJob.count).to eq(0)
      expect(source.reload.last_discovery_error).to be_present
    end
  end

  describe "end-to-end XLSX upload ingestion (I-07 AC: I-06 criteria 1–4 via XLSX)" do
    let(:source) do
      create(:data_source, organization:, adapter_type: "xlsx", name: "Uploads",
                           configuration: {}, credentials: {})
    end

    def upload_workbook(sheets)
      token = XlsxFixture.store(sheets)
      source.update!(
        configuration: { "file_token" => token, "original_filename" => "sales.xlsx",
                         "table_name" => "sales" }
      )
      token
    end

    it "discovers the workbook, selects it and syncs it through the I-04 pipeline with typed columns" do
      upload_workbook(
        "Data" => [
          %w[id name amount updated_at active],
          [ 1, "item 1", 10.5, Date.new(2026, 1, 1), true ],
          [ 2, "item 2", 20, Date.new(2026, 1, 2), false ]
        ]
      )

      batch = run_full_pipeline

      expect(batch.status).to eq("succeeded")
      expect(batch.records_read).to eq(2)
      expect(batch.records_written).to eq(2)
      expect(batch.records_rejected).to eq(0)
      expect(analytics_row_count).to eq(2)

      table = source.data_tables.find_by(table_name: "sales")
      expect(table.columns_metadata.map { |column| column.slice("name", "type") }).to contain_exactly(
        { "name" => "id", "type" => "integer" },
        { "name" => "name", "type" => "text" },
        { "name" => "amount", "type" => "numeric" },
        { "name" => "updated_at", "type" => "date" },
        { "name" => "active", "type" => "boolean" }
      )
      expect(table).to be_selected_for_ingestion
      expect(source.reload.last_synced_at).to be_present
    end

    it "deletes the uploaded workbook once the batch reaches a terminal state (I-06 AC 3 via XLSX)" do
      token = upload_workbook("Data" => [ %w[id], [ 1 ] ])
      expect(CsvUploadStore.exists?(token)).to be(true)

      run_full_pipeline

      expect(CsvUploadStore.exists?(token)).to be(false)
    end

    it "does not duplicate analytics rows when the same workbook is uploaded again (I-06 AC 4 via XLSX)" do
      upload_workbook("Data" => [ %w[id], [ 1 ], [ 2 ] ])
      run_full_pipeline
      expect(analytics_row_count).to eq(2)

      upload_workbook("Data" => [ %w[id], [ 1 ], [ 2 ] ])
      run_full_pipeline

      expect(analytics_row_count).to eq(2)
      expect(IngestionBatch.count).to eq(2)
    end

    it "records a safe failure when the workbook cannot be read" do
      token = CsvUploadStore.store(StringIO.new("not a workbook"))
      source.update!(configuration: { "file_token" => token, "table_name" => "sales" })

      expect { perform }.not_to raise_error

      expect(SyncJob.count).to eq(0)
      expect(source.reload.last_discovery_error).to be_present
      expect(source.last_discovery_error).not_to include(token)
    end
  end
end
