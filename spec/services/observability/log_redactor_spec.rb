require "rails_helper"

RSpec.describe Observability::LogRedactor do
  describe ".redact" do
    it "masks values that follow secret-looking keys" do
      text = "connection failed password=hunter2 retrying"
      expect(described_class.redact(text)).to eq("connection failed password=#{described_class::MASK} retrying")
    end

    it "masks JSON-style and quoted secret fields" do
      expect(described_class.redact('{"api_key": "abcd1234"}')).to include(described_class::MASK)
      expect(described_class.redact('{"api_key": "abcd1234"}')).not_to include("abcd1234")
      expect(described_class.redact("token: 'xyz-999'")).not_to include("xyz-999")
    end

    it "masks URL-embedded credentials but keeps the user" do
      redacted = described_class.redact("postgres://bi_reader:s3cr3t-pw@db.internal:5432/app")

      expect(redacted).to include("bi_reader:")
      expect(redacted).not_to include("s3cr3t-pw")
    end

    it "masks every explicitly listed secret value" do
      redacted = described_class.redact(
        "extract failed near row 12 with value s3cr3t-pw",
        secrets: [ "s3cr3t-pw" ]
      )

      expect(redacted).not_to include("s3cr3t-pw")
      expect(redacted).to include(described_class::MASK)
    end

    it "leaves ordinary log text untouched" do
      text = "sync of source 12 completed with 25 rows"
      expect(described_class.redact(text)).to eq(text)
    end

    it "redacts a seeded connector credential end to end (H-02 AC 2)" do
      source = create(:data_source, credentials: { "username" => "bi_reader", "password" => "sup3rs3cret" })
      message = "driver error for #{source.name}: password=sup3rs3cret " \
                "postgres://bi_reader:sup3rs3cret@db.internal:5432/app"

      redacted = described_class.redact(message, secrets: source.credentials.values)

      expect(redacted).not_to include("sup3rs3cret")
    end
  end
end
