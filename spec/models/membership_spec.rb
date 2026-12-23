require 'rails_helper'

RSpec.describe Membership, type: :model do
  describe "associations" do
    it "belongs to an organization" do
      expect(create(:membership).organization).to be_persisted
    end

    it "belongs to a user" do
      expect(create(:membership).user).to be_persisted
    end
  end

  describe "role" do
    it "accepts exactly the four defined roles" do
      %w[owner admin analyst viewer].each do |role|
        expect(build(:membership, role: role)).to be_valid
      end
    end

    it "rejects an undefined role at model level" do
      membership = build(:membership, role: "superadmin")

      membership.valid?

      expect(membership.errors[:role]).to be_present
    end

    it "rejects an undefined role at DB level (check constraint)" do
      membership = build(:membership, role: "superadmin")

      expect { membership.save(validate: false) }
        .to raise_error(ActiveRecord::CheckViolation)
    end

    it "requires a role" do
      expect(build(:membership, role: nil)).not_to be_valid
    end
  end

  describe "uniqueness" do
    it "rejects a duplicate (organization, user) pair at model level" do
      membership = create(:membership)

      expect { create(:membership, organization: membership.organization, user: membership.user) }
        .to raise_error(ActiveRecord::RecordInvalid, /taken/)
    end

    it "rejects a duplicate (organization, user) pair at DB level" do
      membership = create(:membership)
      duplicate = build(:membership, organization: membership.organization,
                                     user: membership.user, role: "admin")

      expect { duplicate.save(validate: false) }
        .to raise_error(ActiveRecord::RecordNotUnique)
    end
  end

  describe "status" do
    it "defaults to active" do
      expect(create(:membership)).to be_active
    end

    it "rejects an undefined status" do
      expect(build(:membership, status: "archived")).not_to be_valid
    end
  end
end
