require "rails_helper"

RSpec.describe MembershipPolicy do
  subject(:policy) { described_class.new(user, membership) }

  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:membership) { create(:membership, organization:, role: "analyst") }
  let(:role) { "owner" }

  before do
    create(:membership, organization:, user:, role:)
    Current.organization = organization
  end

  after { Current.reset }

  describe "role × action matrix" do
    {
      "owner"   => { index?: true, create?: true, update?: true, destroy?: true,
                     grant_owner?: true, change_to_owner?: true, remove_owner?: true },
      "admin"   => { index?: true, create?: true, update?: true, destroy?: true,
                     grant_owner?: false, change_to_owner?: false, remove_owner?: false },
      "analyst" => { index?: false, create?: false, update?: false, destroy?: false,
                     grant_owner?: false, change_to_owner?: false, remove_owner?: false },
      "viewer"  => { index?: false, create?: false, update?: false, destroy?: false,
                     grant_owner?: false, change_to_owner?: false, remove_owner?: false }
    }.each do |membership_role, expectations|
      context "when the role is #{membership_role}" do
        let(:role) { membership_role }

        expectations.each do |action, expected|
          it "#{expected ? :allows : :denies} #{action}" do
            expect(policy.public_send(action)).to be(expected)
          end
        end
      end
    end
  end

  describe "owner-membership protection (acceptance criterion 4)" do
    let(:membership) { create(:membership, organization:, role: "owner") }

    context "when the role is admin" do
      let(:role) { "admin" }

      %i[update? destroy? grant_owner? change_to_owner? remove_owner?].each do |action|
        it "denies #{action} on an Owner membership" do
          expect(policy.public_send(action)).to be(false)
        end
      end
    end

    context "when the role is owner" do
      let(:role) { "owner" }

      %i[update? destroy? grant_owner? change_to_owner? remove_owner?].each do |action|
        it "allows #{action} on an Owner membership" do
          expect(policy.public_send(action)).to be(true)
        end
      end
    end
  end

  describe described_class::Scope do
    let(:other_organization) { create(:organization) }

    before do
      membership
      create(:membership, organization: other_organization, user: create(:user, email_address: "other.org@example.com"))
    end

    it "resolves only the current organization's memberships" do
      resolved = described_class.new(user, Membership).resolve

      expect(resolved).to contain_exactly(membership, an_object_having_attributes(organization_id: organization.id))
    end

    it "resolves to no records without a current organization" do
      Current.organization = nil

      expect(described_class.new(user, Membership).resolve).to be_empty
    end
  end
end
