require "rails_helper"

# H-01 — the recorder is the single write path into the audit trail: uniform
# shape, sanitized metadata (AC 2) and best-effort delivery (AC 3).
RSpec.describe Audit::Recorder do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:resource) { create(:data_source, organization: organization, name: "Sales DB") }

  describe ".record" do
    it "writes one event with org, user, action, resource and metadata (AC 1)" do
      event = described_class.record(
        organization: organization, user: user, action: "data_source.created",
        resource: resource, metadata: { name: "Sales DB" }
      )

      expect(event).to have_attributes(
        organization: organization, user: user, action: "data_source.created",
        resource_type: "DataSource", resource_id: resource.id, metadata: { "name" => "Sales DB" }
      )
    end

    it "accepts an organization id and tolerates a nil user" do
      event = described_class.record(organization: organization.id, action: "system.event", user: nil)

      expect(event).to have_attributes(organization_id: organization.id, user: nil, resource_type: nil)
    end

    it "drops secret-looking keys whatever their value (AC 2)" do
      event = described_class.record(
        organization: organization, action: "test.secrets", user: user,
        metadata: { password: "pw", credentials: { a: 1 }, api_key: "k", SECRET_TOKEN: "t",
                    client_secret: "s", authorization_header: "h", private_key: "pk",
                    name: "kept" }
      )

      expect(event.metadata).to eq({ "name" => "kept" })
      expect(event.metadata.values.join).not_to include("pw")
    end

    it "keeps scalars and arrays of scalars, drops nested structures (AC 2)" do
      event = described_class.record(
        organization: organization, action: "test.shapes", user: user,
        metadata: { count: 5, ratio: 1.5, flag: true, label: nil, tags: [ "a", 2, false ],
                    nested: { a: 1 }, rows: [ [ 1 ] ] }
      )

      expect(event.metadata).to eq({ "count" => 5, "ratio" => 1.5, "flag" => true, "tags" => [ "a", 2, false ] })
    end

    it "truncates long strings so the trail stays bounded (AC 2)" do
      event = described_class.record(
        organization: organization, action: "test.long", user: user,
        metadata: { blob: "x" * 2_000 }
      )

      expect(event.metadata["blob"].length).to eq(Audit::Recorder::MAX_VALUE_LENGTH)
    end

    it "never breaks the caller when the write fails (AC 3)" do
      allow(AuditEvent).to receive(:create!).and_raise(ActiveRecord::RecordInvalid)
      logged = []
      allow(Rails.logger).to receive(:warn) { |message| logged << message.to_s }

      expect do
        described_class.record(organization: organization, action: "data_source.created", user: user)
      end.not_to raise_error
      expect(AuditEvent.count).to eq(0)
      expect(logged.join).to include("recording failed")
    end
  end
end
