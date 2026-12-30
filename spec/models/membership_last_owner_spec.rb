require "rails_helper"

# Last-owner protection (member-management): an organization must keep at
# least one active owner. Refuses demotion or removal of the sole active
# owner; ownership transfer (grant owner to another member first) works.
RSpec.describe Membership, type: :model do
  let(:organization) { create(:organization) }
  let!(:owner) { create(:membership, organization:, role: "owner") }

  describe "demoting the sole active owner" do
    it "is refused" do
      owner.role = "viewer"

      expect(owner).not_to be_valid
      expect(owner.errors[:base]).to include("the organization must keep at least one active owner")
    end

    it "is refused when deactivating instead of demoting" do
      owner.status = "disabled"

      expect(owner).not_to be_valid
    end

    it "is refused on destroy" do
      expect do
        owner.destroy
      end.not_to change(described_class, :count)

      expect(owner.errors[:base]).to include("the organization must keep at least one active owner")
    end
  end

  describe "with another active owner" do
    it "allows the demotion" do
      create(:membership, organization:, role: "owner")

      owner.update!(role: "viewer")

      expect(owner.reload.role).to eq("viewer")
    end

    it "allows the destruction" do
      create(:membership, organization:, role: "owner")

      expect { owner.destroy }.to change(described_class, :count).by(-1)
    end
  end

  describe "transfer then demote" do
    it "succeeds because an active owner remains at every accepted state" do
      analyst = create(:membership, organization:, role: "analyst")

      analyst.update!(role: "owner")
      owner.update!(role: "viewer")

      expect(organization.memberships.active.owner.count).to eq(1)
      expect(analyst.reload.role).to eq("owner")
    end
  end

  describe "an invited owner membership" do
    it "may be removed while invited (not yet an active owner)" do
      invited_owner = create(:membership, organization:, role: "owner", status: "invited")

      expect { invited_owner.destroy }.to change(described_class, :count).by(-1)
    end

    it "may be activated (gains an owner)" do
      invited_owner = create(:membership, organization:, role: "owner", status: "invited")

      invited_owner.update!(status: "active")

      expect(invited_owner.reload.status).to eq("active")
    end
  end

  describe "creating memberships" do
    it "never triggers the guard" do
      expect do
        create(:membership, organization:, role: "viewer")
      end.to change(described_class, :count).by(1)
    end
  end
end
