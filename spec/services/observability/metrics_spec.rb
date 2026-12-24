require "rails_helper"

RSpec.describe Observability::Metrics do
  # Collects the metric events published while the block runs.
  def capture_events
    events = []
    subscriber = ActiveSupport::Notifications.subscribe(described_class::EVENT_NAME) do |*, payload|
      events << payload
    end
    yield
    events
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  describe ".record" do
    it "publishes a notification event with the metric name, value and stringified labels" do
      events = capture_events do
        described_class.record("query.duration_ms", value: 12.5,
                              labels: { organization_id: 7, dataset_id: 3 })
      end

      expect(events.size).to eq(1)
      expect(events.first[:metric]).to eq("query.duration_ms")
      expect(events.first[:value]).to eq(12.5)
      expect(events.first[:labels]).to eq("organization_id" => "7", "dataset_id" => "3")
    end

    it "mirrors the event as one structured log line" do
      described_class.record("ingestion.rows_written", value: 25, labels: { data_source_id: 9 })

      line = File.readlines(Rails.root.join("log/test.log")).grep(/\[metric\]/).last
      expect(line).to include("metric=ingestion.rows_written")
      expect(line).to include("value=25")
      expect(line).to include("data_source_id=9")
    end

    it "never raises when the log transport fails" do
      allow(Rails.logger).to receive(:info).and_raise(StandardError, "transport down")

      expect do
        described_class.record("query.duration_ms", value: 1, labels: {})
      end.not_to raise_error
    end
  end
end
