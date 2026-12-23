FactoryBot.define do
  factory :data_source do
    organization
    sequence(:name) { |n| "Data source #{n}" }
    adapter_type { "postgresql" }
    configuration { { "host" => "db.example.com", "port" => 5432, "database" => "analytics" } }
    credentials { { "username" => "bi_reader", "password" => "s3cr3t-pw" } }
    status { "active" }
  end
end
