FactoryBot.define do
  factory :dataset do
    organization
    sequence(:name) { |n| "Dataset #{n}" }
    description { "Modeled data" }
    definition { {} }

    # S-02 — a dataset whose version 1 schema snapshot carries a realistic
    # column set (mirrors the connector_items fixture of the ingestion
    # specs), so dimensions/metrics can be validated against real fields.
    trait :with_items_schema do
      after(:build) do |dataset, _evaluator|
        source = create(:data_source, organization: dataset.organization)
        table = create(:data_table, data_source: source, table_name: "connector_items",
                                    columns_metadata: [
                                      { "name" => "id", "type" => "integer", "nullable" => false },
                                      { "name" => "name", "type" => "text", "nullable" => false },
                                      { "name" => "amount", "type" => "integer", "nullable" => false },
                                      { "name" => "active", "type" => "boolean", "nullable" => false },
                                      { "name" => "updated_at", "type" => "timestamp without time zone", "nullable" => false }
                                    ])
        dataset.definition = { "source_tables" => [ table.id ] }
      end
    end
  end

  factory :dataset_version do
    organization { dataset.organization }
    dataset
    # The dataset factory already records version 1 (S-01 AC 1), so a
    # standalone version continues the dataset's numbering.
    version { dataset.current_version + 1 }
    definition_snapshot { {} }
    schema_snapshot { {} }
  end
end
