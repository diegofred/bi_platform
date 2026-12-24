require "rails_helper"

RSpec.describe Observability::JsonLogFormatter do
  def with_logger
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    logger.formatter = described_class.new
    yield logger, io
  end

  it "emits one JSON object per record with severity, timestamp, message and correlation id" do
    with_logger do |logger, io|
      Current.correlation_id = "req-123"
      logger.info("hello world")
      Current.correlation_id = nil

      entry = JSON.parse(io.string.lines.last)
      expect(entry).to include(
        "severity" => "INFO",
        "message" => "hello world",
        "correlation_id" => "req-123"
      )
      expect(entry["timestamp"]).to be_present
    end
  end

  it "redacts secret-looking content before it leaves the process" do
    with_logger do |logger, io|
      logger.info("failed for postgres://bi_reader:s3cr3t-pw@db.internal:5432/app")

      expect(io.string).not_to include("s3cr3t-pw")
      expect(JSON.parse(io.string.lines.last)["message"]).to include("[REDACTED]")
    end
  end

  it "formats exception records as class and message" do
    with_logger do |logger, io|
      begin
        raise RuntimeError, "password=hunter2"
      rescue RuntimeError => e
        logger.error(e)
      end

      entry = JSON.parse(io.string.lines.last)
      expect(entry["message"]).to include("RuntimeError: password=")
      expect(entry["message"]).not_to include("hunter2")
    end
  end

  it "answers the TaggedLogging API and carries tags as a JSON field" do
    io = StringIO.new
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(io))
    logger.formatter = described_class.new
    logger.tagged("request-abc") { logger.info("tagged line") }

    entry = JSON.parse(io.string.lines.last)
    expect(entry["tags"]).to eq([ "request-abc" ])
    expect(entry["message"]).to eq("tagged line")
  end
end
