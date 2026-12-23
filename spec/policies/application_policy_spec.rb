require "rails_helper"

RSpec.describe ApplicationPolicy do
  subject(:policy) { described_class.new(user, record) }

  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:record) { Object.new }
  let(:role) { nil }

  before do
    create(:membership, organization:, user:, role:) if role
    Current.organization = organization
  end

  after { Current.reset }

  # Role × capability matrix of plan §6.2.
  {
    "owner"   => { owner?: true, admin?: false, analyst?: false, viewer?: false,
                   manage_members?: true, manage_resources?: true, manage_connector_settings?: true,
                   model_data?: true, view_reports?: true },
    "admin"   => { owner?: false, admin?: true, analyst?: false, viewer?: false,
                   manage_members?: true, manage_resources?: true, manage_connector_settings?: true,
                   model_data?: true, view_reports?: true },
    "analyst" => { owner?: false, admin?: false, analyst?: true, viewer?: false,
                   manage_members?: false, manage_resources?: false, manage_connector_settings?: false,
                   model_data?: true, view_reports?: true },
    "viewer"  => { owner?: false, admin?: false, analyst?: false, viewer?: true,
                   manage_members?: false, manage_resources?: false, manage_connector_settings?: false,
                   model_data?: false, view_reports?: true }
  }.each do |membership_role, expectations|
    context "when the role is #{membership_role}" do
      let(:role) { membership_role }

      expectations.each do |capability, expected|
        it "#{expected ? :grants : :denies} #{capability}" do
          expect(policy.public_send(capability)).to be(expected)
        end
      end
    end
  end

  context "when the user has no membership in the current organization" do
    %i[owner? admin? analyst? viewer? manage_members? manage_resources? manage_connector_settings? model_data? view_reports?].each do |capability|
      it "denies #{capability} (fail closed)" do
        expect(policy.public_send(capability)).to be(false)
      end
    end
  end

  context "when there is no signed-in user" do
    let(:user) { nil }

    %i[manage_members? manage_resources? model_data? view_reports?].each do |capability|
      it "denies #{capability} (fail closed)" do
        expect(policy.public_send(capability)).to be(false)
      end
    end
  end

  # Base actions deny by default; every resource policy must opt in explicitly.
  %i[index? show? create? new? update? edit? destroy?].each do |action|
    describe "##{action}" do
      %w[owner admin analyst viewer].each do |membership_role|
        context "when the role is #{membership_role}" do
          let(:role) { membership_role }

          it "denies #{action}" do
            expect(policy.public_send(action)).to be(false)
          end
        end
      end
    end
  end

  describe ApplicationPolicy::Scope do
    it "resolves to no records (fail closed)" do
      expect(described_class.new(user, Membership).resolve).to be_empty
    end
  end
end
