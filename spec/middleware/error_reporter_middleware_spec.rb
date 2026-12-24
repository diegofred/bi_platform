require "rails_helper"

RSpec.describe ErrorReporterMiddleware do
  # Records report calls so the assertions can inspect error and context
  # without fighting double keyword-arg verification.
  let(:adapter) do
    Class.new(Observability::ErrorTracker::NullAdapter) do
      attr_reader :calls

      def initialize
        @calls = []
      end

      def report(error, context: {})
        @calls << [ error, context ]
        true
      end
    end.new
  end

  let(:ok_app) { ->(_env) { [ 200, {}, [ "ok" ] ] } }
  let(:failing_app) { ->(_env) { raise RuntimeError, "password=hunter2" } }

  before do
    allow(Observability::ErrorTracker).to receive(:adapter).and_return(adapter)
  end

  it "passes successful responses through without reporting" do
    described_class.new(ok_app).call({ "PATH_INFO" => "/up" })

    expect(adapter.calls).to be_empty
  end

  it "reports unhandled exceptions with the correlation id and path, then re-raises" do
    Current.correlation_id = "req-9"
    expect do
      described_class.new(failing_app).call({ "PATH_INFO" => "/reports", "action_dispatch.request_id" => "req-9" })
    end.to raise_error(RuntimeError, "password=hunter2")

    expect(adapter.calls.size).to eq(1)
    reported, context = adapter.calls.first
    expect(reported).to be_a(RuntimeError)
    expect(context).to include(correlation_id: "req-9", path: "/reports")
  end
end
