# This file should ensure the existence of records required to run the application in every environment (production,
# development, test). The code here should be idempotent so that it can be executed at any point in every environment.
# The data can then be loaded with the bin/rails db:seed command (or created alongside the database with db:setup).

# Dev convenience login (H-07 follow-up): a local owner account with its own
# organization, so `bin/rails db:seed` gives a working session without going
# through registration. Idempotent: re-running the seed never duplicates.
# Password is a documented development-only value — never seed real users.
if Rails.env.local?
  user = User.find_or_create_by!(email_address: "owner@bi.local") do |u|
    u.password = "dev-password-1"
  end
  organization = Organization.find_or_create_by!(name: "Dev Organization")
  Membership.find_or_create_by!(organization: organization, user: user) do |m|
    m.role = "owner"
    m.status = "active"
  end
end
