require 'rails_helper'

RSpec.describe User, type: :model do
  describe "password handling" do
    it "stores a bcrypt digest, never the plaintext" do
      user = create(:user, password: "s3cret-pw")

      expect(user.password_digest).to start_with("$2a$")
    end

    it "authenticates with the correct password" do
      user = create(:user, password: "s3cret-pw")

      expect(user.authenticate("s3cret-pw")).to eq(user)
    end

    it "rejects a wrong password" do
      user = create(:user, password: "s3cret-pw")

      expect(user.authenticate("wrong")).to be_falsey
    end

    it "rejects a password shorter than 8 characters" do
      expect { create(:user, password: "short") }
        .to raise_error(ActiveRecord::RecordInvalid, /too short/)
    end
  end

  describe "email normalization" do
    it "strips and downcases the address" do
      user = create(:user, email_address: "  Mixed@Example.COM ")

      expect(user.email_address).to eq("mixed@example.com")
    end
  end

  describe "validations" do
    it "rejects duplicate email addresses" do
      create(:user, email_address: "dup@example.com")

      expect { create(:user, email_address: "dup@example.com") }
        .to raise_error(ActiveRecord::RecordInvalid, /taken/)
    end

    it "rejects an invalid email format" do
      expect { create(:user, email_address: "not-an-email") }
        .to raise_error(ActiveRecord::RecordInvalid)
    end
  end
end
