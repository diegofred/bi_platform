FactoryBot.define do
  factory :membership do
    organization
    user
    role { "viewer" }
    status { "active" }
  end
end
