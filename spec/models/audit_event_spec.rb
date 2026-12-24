require "rails_helper"

RSpec.describe AuditEvent do
  describe "associations and validations" do
    it "belongs to an organization and optionally to a user" do
      event = create(:audit_event)

      expect(event.organization).to be_present
      expect(event.user).to be_present
      expect(build(:audit_event, user: nil)).to be_valid
    end

    it "requires an action" do
      expect(build(:audit_event, action: nil)).not_to be_valid
    end
  end

  describe ".recent" do
    it "orders newest first" do
      older = create(:audit_event, created_at: 2.hours.ago)
      newer = create(:audit_event, created_at: 1.hour.ago)

      expect(described_class.recent.limit(2)).to eq([ newer, older ])
    end
  end
end
