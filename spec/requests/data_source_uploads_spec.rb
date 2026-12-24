require "rails_helper"

RSpec.describe "CSV uploads", type: :request do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }
  let(:source) do
    create(:data_source, organization:, adapter_type: "csv", name: "Uploads",
                         configuration: {}, credentials: {})
  end
  let(:csv_content) { "id,name\n1,Ada\n2,Grace\n" }
  let(:upload) do
    Rack::Test::UploadedFile.new(StringIO.new(csv_content), "text/csv", original_filename: "sales.csv")
  end

  before do
    create(:membership, organization:, user: admin, role: "admin")
    sign_in admin
    CsvUploadStore.root.mkpath
    CsvUploadStore.clear!
  end

  after { CsvUploadStore.clear! }

  describe "POST /data_sources/:data_source_id/upload" do
    it "stores the file, records the token server-side and enqueues ingestion (I-06 AC 3)" do
      expect do
        post data_source_upload_path(source), params: { file: upload }
      end.to have_enqueued_job(CsvUploadIngestionJob)
             .with(organization.id, source.id, admin.id)

      expect(response).to redirect_to(data_source_path(source))
      expect(flash[:notice]).to include("sales.csv")

      source.reload
      token = source.configuration["file_token"]
      expect(token).to match(/\A[0-9a-f]{32}\z/)
      expect(CsvUploadStore.exists?(token)).to be(true)
      expect(source.configuration["original_filename"]).to eq("sales.csv")
      expect(source.configuration["table_name"]).to eq("sales")
    end

    it "rejects a missing file before anything is stored" do
      expect do
        post data_source_upload_path(source), params: {}
      end.not_to have_enqueued_job(CsvUploadIngestionJob)

      expect(response).to redirect_to(data_source_path(source))
      expect(flash[:alert]).to eq("Choose a CSV file to upload.")
      expect(source.reload.configuration["file_token"]).to be_nil
    end

    it "rejects a wrong extension (I-06 AC 2)" do
      upload = Rack::Test::UploadedFile.new(
        StringIO.new(csv_content), "text/csv", original_filename: "sales.txt"
      )

      post data_source_upload_path(source), params: { file: upload }

      expect(flash[:alert]).to eq("The file must have a .csv extension.")
      expect(CsvUploadStore.root.children).to be_empty
    end

    it "rejects an executable renamed .csv by sniffing the real content type (I-06 AC 2)" do
      # ELF magic bytes: a real executable content, whatever the name says.
      executable = Rack::Test::UploadedFile.new(
        StringIO.new("\x7FELF\x02\x01\x01" + "\0" * 16 + "binary"),
        "text/csv", original_filename: "evil.csv"
      )

      post data_source_upload_path(source), params: { file: executable }

      expect(flash[:alert]).to include("The file content is not CSV")
      expect(CsvUploadIngestionJob).not_to have_been_enqueued
      expect(source.reload.configuration["file_token"]).to be_nil
    end

    it "rejects an oversized file before processing (I-06 AC 2)" do
      stub_const("CsvUploadStore::MAX_FILE_BYTES", 16)

      upload = Rack::Test::UploadedFile.new(
        StringIO.new(csv_content), "text/csv", original_filename: "big.csv"
      )

      post data_source_upload_path(source), params: { file: upload }

      expect(flash[:alert]).to include("exceeds the")
      expect(CsvUploadIngestionJob).not_to have_been_enqueued
    end

    it "rejects an upload body over the HTTP limit with 413 before processing (H-03 AC 3)" do
      stub_const("DataSourceUploadsController::UPLOAD_BODY_LIMIT_BYTES", 64)

      expect do
        post data_source_upload_path(source), params: { file: upload }
      end.not_to have_enqueued_job(CsvUploadIngestionJob)

      expect(response).to have_http_status(:payload_too_large)
      expect(flash[:alert]).to include("request limit")
      expect(source.reload.configuration["file_token"]).to be_nil
      expect(CsvUploadStore.root.children).to be_empty
    end

    it "answers an oversized upload body with a JSON 413 for JSON requests (H-03 AC 3)" do
      stub_const("DataSourceUploadsController::UPLOAD_BODY_LIMIT_BYTES", 64)

      post data_source_upload_path(source), params: { file: upload }, as: :json

      expect(response).to have_http_status(:payload_too_large)
      expect(response.parsed_body.dig("error", "code")).to eq("payload_too_large")
      expect(CsvUploadIngestionJob).not_to have_been_enqueued
    end

    it "rejects a file over the row limit before processing (I-06 AC 2)" do
      stub_const("CsvUploadStore::MAX_ROWS", 1)

      upload = Rack::Test::UploadedFile.new(
        StringIO.new(csv_content), "text/csv", original_filename: "rows.csv"
      )

      post data_source_upload_path(source), params: { file: upload }

      expect(flash[:alert]).to include("row limit")
      expect(CsvUploadIngestionJob).not_to have_been_enqueued
    end

    it "rejects an upload while a sync is still active" do
      create(:sync_job, data_source: source, status: "running")

      post data_source_upload_path(source), params: { file: upload }

      expect(flash[:alert]).to include("sync is already running")
      expect(CsvUploadIngestionJob).not_to have_been_enqueued
    end

    it "denies an analyst (server-side, I-06 policy)" do
      analyst = create(:user)
      create(:membership, organization:, user: analyst, role: "analyst")
      sign_in analyst

      post data_source_upload_path(source), params: { file: upload }

      expect(response).to redirect_to(root_path)
      expect(CsvUploadIngestionJob).not_to have_been_enqueued
    end

    it "denies a viewer" do
      viewer = create(:user)
      create(:membership, organization:, user: viewer, role: "viewer")
      sign_in viewer

      post data_source_upload_path(source), params: { file: upload }

      expect(response).to redirect_to(root_path)
    end

    it "404s for another organization's source (tenant isolation)" do
      other = create(:data_source, adapter_type: "csv")

      post data_source_upload_path(other), params: { file: upload }

      expect(response).to have_http_status(:not_found)
    end

    it "rejects the upload for a non-file source" do
      postgres = create(:data_source, organization:, adapter_type: "postgresql")

      post data_source_upload_path(postgres), params: { file: upload }

      expect(flash[:alert]).to eq("Only CSV and XLSX data sources accept file uploads.")
      expect(CsvUploadIngestionJob).not_to have_been_enqueued
    end
  end
end
