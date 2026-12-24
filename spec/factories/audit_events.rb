FactoryBot.define do
  factory :audit_event do
    organization
    user
    sequence(:action) { |n| "test.action_#{n}" }
    resource_type { "DataSource" }
    resource_id { 1 }
    metadata { { "name" => "Sales DB" } }
  end
end
