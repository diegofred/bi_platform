require "rails_helper"

RSpec.describe DataSource, type: :model do
  describe "validations" do
    it "requires a name" do
      expect(build(:data_source, name: nil)).not_to be_valid
    end

    it "requires an adapter type" do
      expect(build(:data_source, adapter_type: nil)).not_to be_valid
    end

    it "accepts each of the five MVP adapters" do
      DataSource::ADAPTER_TYPES.each do |adapter_type|
        expect(build(:data_source, adapter_type:)).to be_valid
      end
    end

    it "rejects an adapter outside the MVP allowlist (D-01 AC 3)" do
      source = build(:data_source, adapter_type: "oracle")

      expect(source).not_to be_valid
    end

    it "reports an error for an adapter outside the allowlist" do
      source = build(:data_source, adapter_type: "oracle")
      source.valid?

      expect(source.errors[:adapter_type]).to be_present
    end

    it "rejects unknown statuses" do
      expect(build(:data_source, status: "deleted")).not_to be_valid
    end
  end

  describe "credential encryption (D-01 AC 2)" do
    let(:data_source) do
      create(:data_source, credentials: { "username" => "bi_reader", "password" => "s3cr3t-pw" })
    end

    it "stores a non-empty ciphertext" do
      raw = data_source.attributes_before_type_cast["credentials_ciphertext"]

      expect(raw).to be_present
    end

    it "stores ciphertext instead of plaintext" do
      raw = data_source.attributes_before_type_cast["credentials_ciphertext"]

      expect(raw).not_to include("s3cr3t-pw", "bi_reader")
    end

    it "round-trips the secret" do
      expect(data_source.reload.credentials).to eq("username" => "bi_reader", "password" => "s3cr3t-pw")
    end

    it "re-encrypts replaced credentials" do
      data_source.update!(credentials: { "username" => "rotated", "password" => "new-pw" })

      expect(data_source.reload.credentials).to eq("username" => "rotated", "password" => "new-pw")
    end

    it "excludes secrets from serialization" do
      json = create(:data_source).as_json

      expect(json.keys).not_to include("credentials", "credentials_ciphertext")
    end
  end

  describe "status" do
    it "defaults to active" do
      expect(described_class.new.status).to eq("active")
    end
  end
end
