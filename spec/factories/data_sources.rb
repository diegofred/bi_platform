FactoryBot.define do
  factory :data_source do
    organization
    sequence(:name) { |n| "Data source #{n}" }
    adapter_type { "postgresql" }
    configuration { { "host" => "db.example.com", "port" => 5432, "database" => "analytics" } }
    credentials { { "username" => "bi_reader", "password" => "s3cr3t-pw" } }
    status { "active" }
  end

  factory :data_table do
    organization
    data_source
    sequence(:table_name) { |n| "table_#{n}" }
    display_name { table_name&.tr("_", " ") }
    columns_metadata { [ { "name" => "id", "type" => "integer", "nullable" => false } ] }
    selected_for_ingestion { false }
  end
end
