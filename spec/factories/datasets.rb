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

    # S-03 — a dataset with an arbitrary schema snapshot, so relationship
    # specs can build key columns of any type on either endpoint.
    trait :with_schema do
      transient do
        source_table_name { "connector_custom" }
        schema_columns { [ { "name" => "id", "type" => "integer", "nullable" => false } ] }
      end

      after(:build) do |dataset, evaluator|
        source = create(:data_source, organization: dataset.organization)
        table = create(:data_table, data_source: source, table_name: evaluator.source_table_name,
                                    columns_metadata: evaluator.schema_columns)
        dataset.definition = { "source_tables" => [ table.id ] }
      end
    end
  end

  factory :dataset_relationship do
    association :dataset, :with_items_schema
    relationship_type { "foreign_key" }
    # The default target shares the source's schema, so the default keys
    # (id → id) validate against both snapshots.
    cardinality { "many_to_one" }
    source_key { "id" }
    target_key { "id" }
    status { "active" }

    after(:build) do |relationship, _evaluator|
      relationship.related_dataset ||=
        create(:dataset, :with_items_schema, organization: relationship.dataset.organization)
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
