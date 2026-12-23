FactoryBot.define do
  factory :dimension do
    association :dataset, :with_items_schema
    sequence(:name) { |n| "Dimension #{n}" }
    field_name { "name" }
    data_type { "string" }
    filterable { true }
    groupable { true }
    position { 0 }
  end

  factory :metric do
    association :dataset, :with_items_schema
    sequence(:name) { |n| "Metric #{n}" }
    field_name { "amount" }
    aggregation { "SUM" }
    is_active { true }
  end
end
