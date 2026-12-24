require "rails_helper"

# H-02 AC 1 — a request and the jobs it spawns share one correlation id:
# the middleware resolves it server-side, the JSON formatter stamps every
# log record with it, and ApplicationJob serializes it into the spawned job.
RSpec.describe "Observability correlation and redaction", type: :request do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }
  let(:source) { create(:data_source, organization: organization) }

  before do
    create(:membership, organization: organization, user: admin, role: "admin")
    sign_in admin
  end

  def recent_log_lines(count = 200)
    File.readlines(Rails.root.join("log/test.log")).last(count)
  end

  describe "correlation id (AC 1)" do
    it "stamps every log record of the request with the resolved request id" do
      source # materialize the record before the log window starts
      before_request = File.readlines(Rails.root.join("log/test.log")).size

      post test_connection_data_source_path(source)

      request_id = response.headers["X-Request-Id"]
      expect(request_id).to be_present

      stamped = File.readlines(Rails.root.join("log/test.log")).drop(before_request)
                    .filter_map do |line|
        JSON.parse(line) if line.start_with?("{")
      rescue JSON::ParserError
        nil
      end
      expect(stamped).to be_present
      expect(stamped).to all(include("correlation_id" => request_id))
    end

    it "propagates the request id into the spawned job's serialized payload" do
      expect do
        post test_connection_data_source_path(source)
      end.to have_enqueued_job(TestDataSourceConnectionJob)

      request_id = response.headers["X-Request-Id"]
      payload = ActiveJob::Base.queue_adapter.enqueued_jobs
                 .find { |job| job[:job] == TestDataSourceConnectionJob }

      expect(payload["correlation_id"]).to eq(request_id)
    end
  end

  describe "log redaction (AC 2)" do
    it "never writes a submitted credential value to the logs" do
      secret = "plaintedential-#{SecureRandom.hex(8)}"
      post data_sources_path, params: { data_source: {
        name: "Sales DB",
        adapter_type: "postgresql",
        configuration: { host: "db.example.com", port: 5432 },
        credentials: { username: "bi_reader", password: secret }
      } }

      expect(response).to redirect_to(data_source_path(DataSource.order(:id).last))
      expect(recent_log_lines.join).not_to include(secret)
    end
  end
end
