RSpec.describe "XLSX uploads", type: :request do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }
  let(:source) do
    create(:data_source, organization:, adapter_type: "xlsx", name: "Uploads",
                         configuration: {}, credentials: {})
  end
  let(:workbook) do
    XlsxFixture.build(
      "Data" => [
        %w[id name amount],
        [ 1, "item 1", 10.5 ],
        [ 2, "item 2", 20 ]
      ]
    )
  end
  let(:upload) do
    Rack::Test::UploadedFile.new(
      StringIO.new(workbook), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
      original_filename: "sales.xlsx"
    )
  end

  before do
    create(:membership, organization:, user: admin, role: "admin")
    sign_in admin
    CsvUploadStore.root.mkpath
    CsvUploadStore.clear!
  end

  after { CsvUploadStore.clear! }

  describe "POST /data_sources/:data_source_id/upload" do
    it "stores the file, records the token and derived table name server-side and enqueues ingestion (I-07: same upload rules as I-06)" do
      expect do
        post data_source_upload_path(source), params: { file: upload }
      end.to have_enqueued_job(CsvUploadIngestionJob)
             .with(organization.id, source.id, admin.id)

      expect(response).to redirect_to(data_source_path(source))
      expect(flash[:notice]).to include("sales.xlsx")

      source.reload
      token = source.configuration["file_token"]
      expect(token).to match(/\A[0-9a-f]{32}\z/)
      expect(CsvUploadStore.exists?(token)).to be(true)
      expect(source.configuration["original_filename"]).to eq("sales.xlsx")
      expect(source.configuration["table_name"]).to eq("sales")
    end

    it "rejects a wrong extension (I-06 AC 2 via XLSX)" do
      upload = Rack::Test::UploadedFile.new(
        StringIO.new(workbook), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        original_filename: "sales.xls"
      )

      post data_source_upload_path(source), params: { file: upload }

      expect(flash[:alert]).to eq("The file must have a .xlsx extension.")
      expect(CsvUploadStore.root.children).to be_empty
    end

    it "rejects an executable renamed .xlsx by sniffing the real content type (I-06 AC 2 via XLSX)" do
      executable = Rack::Test::UploadedFile.new(
        StringIO.new("\x7FELF\x02\x01\x01" + "\0" * 16 + "binary"),
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", original_filename: "evil.xlsx"
      )

      post data_source_upload_path(source), params: { file: executable }

      expect(flash[:alert]).to include("The file content is not XLSX")
      expect(CsvUploadIngestionJob).not_to have_been_enqueued
      expect(source.reload.configuration["file_token"]).to be_nil
    end

    it "rejects a plain zip that is not an OOXML workbook" do
      not_a_workbook = Rack::Test::UploadedFile.new(
        StringIO.new("PK\x03\x04not-a-workbook"),
        "application/zip", original_filename: "archive.xlsx"
      )

      post data_source_upload_path(source), params: { file: not_a_workbook }

      expect(flash[:alert]).to include("could not be read as an XLSX workbook")
        .or(include("The file content is not XLSX"))
      expect(CsvUploadIngestionJob).not_to have_been_enqueued
    end

    it "rejects a file over the row limit before processing (I-06 AC 2 via XLSX)" do
      stub_const("CsvUploadStore::MAX_ROWS", 1)
      big = XlsxFixture.build(
        "Data" => [ %w[id name] ] + (1..3).map { |i| [ i, "item #{i}" ] }
      )
      upload = Rack::Test::UploadedFile.new(
        StringIO.new(big), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        original_filename: "rows.xlsx"
      )

      post data_source_upload_path(source), params: { file: upload }

      expect(flash[:alert]).to include("row limit")
      expect(CsvUploadIngestionJob).not_to have_been_enqueued
    end

    it "denies an analyst (server-side, same policy as I-06)" do
      analyst = create(:user)
      create(:membership, organization:, user: analyst, role: "analyst")
      sign_in analyst

      post data_source_upload_path(source), params: { file: upload }

      expect(response).to redirect_to(root_path)
      expect(CsvUploadIngestionJob).not_to have_been_enqueued
    end

    it "404s for another organization's source (tenant isolation)" do
      other = create(:data_source, adapter_type: "xlsx")

      post data_source_upload_path(other), params: { file: upload }

      expect(response).to have_http_status(:not_found)
    end
  end
end
