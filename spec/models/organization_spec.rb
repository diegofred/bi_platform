require 'rails_helper'

RSpec.describe Organization, type: :model do
  describe "validations" do
    it "requires a name" do
      expect(build(:organization, name: nil)).not_to be_valid
    end

    it "generates a URL-safe slug from the name" do
      organization = create(:organization, name: "Acme Analytics!")

      expect(organization.slug).to eq("acme-analytics")
    end

    it "keeps an explicitly provided slug" do
      organization = create(:organization, name: "Whatever", slug: "custom-slug")

      expect(organization.slug).to eq("custom-slug")
    end

    it "rejects a slug that is not URL-safe" do
      expect(build(:organization, slug: "not URL safe!")).not_to be_valid
    end

    it "rejects duplicate slugs at model level" do
      create(:organization, slug: "taken")

      expect { create(:organization, slug: "taken") }
        .to raise_error(ActiveRecord::RecordInvalid, /taken/)
    end

    it "rejects duplicate slugs at DB level" do
      create(:organization, slug: "taken")

      organization = build(:organization, name: "Other", slug: "taken")

      expect { organization.save(validate: false) }
        .to raise_error(ActiveRecord::RecordNotUnique)
    end

    it "uniquifies a generated slug when the base is taken" do
      create(:organization, name: "Acme")
      second = create(:organization, name: "Acme")

      expect(second.slug).to eq("acme-2")
    end
  end

  describe "associations" do
    it "destroys memberships with the organization" do
      organization = create(:organization)
      create(:membership, organization: organization)

      expect { organization.destroy }
        .to change(Membership, :count).by(-1)
    end
  end

  describe "#save_with_owner" do
    it "makes the creator an Owner membership" do
      user = create(:user)
      organization = described_class.new(name: "Acme")

      organization.save_with_owner(user)

      expect(organization.memberships.sole.user).to eq(user)
    end

    it "grants the owner role to the creator" do
      organization = described_class.new(name: "Acme")
      organization.save_with_owner(create(:user))

      expect(organization.memberships.sole).to be_owner
    end

    it "starts the owner membership as active" do
      organization = described_class.new(name: "Acme")
      organization.save_with_owner(create(:user))

      expect(organization.memberships.sole).to be_active
    end

    it "returns false when the owner membership fails" do
      organization = described_class.new(name: "Acme")

      expect(organization.save_with_owner(nil)).to be(false)
    end

    it "persists nothing when the owner membership fails" do
      organization = described_class.new(name: "Acme")

      expect do
        organization.save_with_owner(nil)
      end.not_to change(described_class, :count)
    end

    it "leaves no memberships behind when the owner membership fails" do
      organization = described_class.new(name: "Acme")

      expect do
        organization.save_with_owner(nil)
      end.not_to change(Membership, :count)
    end

    it "exposes validation errors on failure" do
      organization = described_class.new(name: "")

      organization.save_with_owner(create(:user))

      expect(organization.errors[:name]).to be_present
    end
  end

  describe "connector host allowlist (D-07)" do
    it "defaults to an empty allowlist" do
      expect(create(:organization).connector_host_allowlist).to eq([])
    end

    it "normalizes, trims and deduplicates entries" do
      organization = build(:organization)
      organization.connector_host_allowlist = [ " DB.Internal.Example ", "db.internal.example", "", "10.0.0.0/8" ]

      expect(organization.connector_host_allowlist).to eq([ "db.internal.example", "10.0.0.0/8" ])
    end

    it "stores the allowlist in the settings JSONB" do
      organization = create(:organization)
      organization.update!(connector_host_allowlist: [ "db.internal.example" ])

      expect(organization.reload.settings["connector_host_allowlist"]).to eq([ "db.internal.example" ])
    end

    it "accepts valid host and network entries" do
      organization = build(:organization, connector_host_allowlist: %w[db.internal.example 10.0.0.0/8 192.168.1.5])

      expect(organization).to be_valid
    end

    it "rejects an entry that is neither a host nor a network" do
      organization = build(:organization, connector_host_allowlist: [ "not a host!" ])

      expect(organization).not_to be_valid
    end

    it "reports the offending entry in the validation error" do
      organization = build(:organization, connector_host_allowlist: [ "not a host!" ])
      organization.valid?

      expect(organization.errors[:connector_host_allowlist].join).to include("not a host!")
    end

    it "rejects a malformed CIDR entry" do
      organization = build(:organization, connector_host_allowlist: [ "10.0.0.0/33" ])

      expect(organization).not_to be_valid
    end
  end
end
