require "rails_helper"

# H-02 — the ApplicationJob half of the correlation contract: the request's
# correlation id survives serialization into the job payload, is restored
# into the Current context at deserialize time, and a job enqueued without
# a request gets a fresh id.
RSpec.describe "Job correlation propagation", type: :job do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user) }
  let(:source) { create(:data_source, organization: organization) }

  after { Current.correlation_id = nil }

  it "serializes the current correlation id into the job payload" do
    Current.correlation_id = "req-42"
    job = TestDataSourceConnectionJob.new(organization.id, source.id, admin.id)

    expect(job.serialize["correlation_id"]).to eq("req-42")
  end

  it "restores the correlation id into Current at deserialize time" do
    serialized = { "job_class" => "TestDataSourceConnectionJob",
                   "correlation_id" => "req-42",
                   "arguments" => [ organization.id, source.id, admin.id ] }

    job = TestDataSourceConnectionJob.deserialize(serialized)

    expect(Current.correlation_id).to eq("req-42")
    expect(job).to be_a(TestDataSourceConnectionJob)
  end

  it "assigns a fresh id when the payload carries none" do
    serialized = { "job_class" => "TestDataSourceConnectionJob",
                   "arguments" => [ organization.id, source.id, admin.id ] }

    TestDataSourceConnectionJob.deserialize(serialized)

    expect(Current.correlation_id).to be_present
    expect(Current.correlation_id).not_to eq("req-42")
  end

  it "carries the current correlation id through enqueue into the test adapter payload" do
    Current.correlation_id = "req-77"
    TestDataSourceConnectionJob.perform_later(organization.id, source.id, admin.id)

    payload = enqueued_jobs.find { |job| job[:job] == TestDataSourceConnectionJob }
    expect(payload["correlation_id"]).to eq("req-77")
  end
end
