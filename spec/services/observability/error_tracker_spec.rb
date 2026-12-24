require "rails_helper"

RSpec.describe Observability::ErrorTracker do
  let(:error) { RuntimeError.new("query exploded password=hunter2") }

  after do
    # The initializer materializes the default adapter; restore it so other
    # examples never see a swapped backend.
    described_class.adapter = nil
  end

  describe "default (Null) adapter" do
    it "reports the error into the structured log, redacted" do
      described_class.report(error, context: { correlation_id: "req-1" })

      line = File.readlines(Rails.root.join("log/test.log")).grep(/\[error_tracker\]/).last
      expect(line).to include("RuntimeError")
      expect(line).not_to include("hunter2")
      expect(line).to include("correlation_id=req-1")
    end
  end

  describe "adapter interface" do
    it "delegates to the configured adapter" do
      adapter = instance_double(Observability::ErrorTracker::NullAdapter, report: true)
      described_class.adapter = adapter

      described_class.report(error, context: { path: "/up" })

      expect(adapter).to have_received(:report).with(error, context: { path: "/up" })
    end

    it "swallows adapter failures so reporting never masks the original error" do
      adapter = instance_double(Observability::ErrorTracker::NullAdapter)
      allow(adapter).to receive(:report).and_raise(StandardError, "tracker down")
      described_class.adapter = adapter

      expect(described_class.report(error, context: {})).to be(false)
    end
  end
end
