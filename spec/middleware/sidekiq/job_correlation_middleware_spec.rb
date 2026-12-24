require "rails_helper"

RSpec.describe Sidekiq::JobCorrelationMiddleware do
  let(:middleware) { described_class.new }
  let(:queue) { instance_double(Sidekiq::Queue, size: 3) }

  before do
    allow(Sidekiq::Queue).to receive(:new).with("default").and_return(queue)
  end

  after { Current.correlation_id = nil }

  it "correlates ActiveJob payloads (correlation id inside the serialized hash) and emits metrics" do
    payload = {
      "class" => "ActiveJob::JobWrapper", "wrapped" => "TestDataSourceConnectionJob",
      "args" => [ { "job_class" => "TestDataSourceConnectionJob", "correlation_id" => "req-7" } ]
    }

    seen = nil
    expect(middleware.call(nil, payload, "default") { seen = Current.correlation_id }).not_to be(false)
    expect(seen).to eq("req-7")

    lines = File.readlines(Rails.root.join("log/test.log")).grep(/\[metric\]/).last(2)
    expect(lines.join).to include("metric=sidekiq.queue_depth")
    expect(lines.join).to include("metric=sidekiq.job_duration_ms")
    expect(lines.join).to include("job_class=TestDataSourceConnectionJob")
  end

  it "reads a plain Sidekiq job's top-level correlation id and generates one when absent" do
    plain = { "class" => "SmokeJob", "args" => [ 1 ] }
    seen = nil
    expect(middleware.call(nil, plain, "default") { seen = Current.correlation_id }).not_to be(false)
    expect(seen).to be_present

    top_level = { "class" => "SmokeJob", "args" => [ 1 ], "correlation_id" => "job-42" }
    seen = nil
    expect(middleware.call(nil, top_level, "default") { seen = Current.correlation_id }).not_to be(false)
    expect(seen).to eq("job-42")
  end

  it "clears the correlation id after the job" do
    payload = { "class" => "SmokeJob", "args" => [], "correlation_id" => "job-42" }
    middleware.call(nil, payload, "default") { }

    expect(Current.correlation_id).to be_nil
  end

  it "reports unhandled job errors to the error tracker and re-raises" do
    adapter = Class.new(Observability::ErrorTracker::NullAdapter) do
      attr_reader :calls

      def initialize
        @calls = []
      end

      def report(error, context: {})
        @calls << [ error, context ]
        true
      end
    end.new
    allow(Observability::ErrorTracker).to receive(:adapter).and_return(adapter)
    payload = { "class" => "SmokeJob", "args" => [], "correlation_id" => "job-9" }

    expect do
      middleware.call(nil, payload, "default") { raise RuntimeError, "job exploded" }
    end.to raise_error(RuntimeError, "job exploded")

    expect(adapter.calls.size).to eq(1)
    reported, context = adapter.calls.first
    expect(reported).to be_a(RuntimeError)
    expect(context).to include(correlation_id: "job-9", job_class: "SmokeJob", queue: "default")
  end
end
