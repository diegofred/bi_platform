FactoryBot.define do
  factory :report do
    organization
    # The dataset always belongs to the report's own organization (the
    # model validation and the composite foreign key both enforce this).
    dataset { association :dataset, organization: organization }
    sequence(:name) { |n| "Report #{n}" }
    description { "Saved analysis" }
    # A minimal valid definition against the report's own dataset (Q-01:
    # the slug resolves inside the organization; no fields referenced).
    query_definition { { "dataset" => dataset.slug } }

    # R-01 — a report over a queryable dataset: semantic fields matching
    # the connector_items fixture schema, so the definition
    # { dataset, dimensions: [name], metrics: [total_revenue] } validates
    # and runs against a materialized analytics table. A dataset passed
    # explicitly is kept when it already models the fixture schema, and
    # existing semantic fields are never duplicated.
    trait :with_items_definition do
      after(:build) do |report, _evaluator|
        unless report.dataset&.definition_source_table_ids&.any?
          report.dataset = create(:dataset, :with_items_schema, organization: report.organization)
        end
        dataset = report.dataset
        unless dataset.dimensions.exists?(name: "name")
          create(:dimension, dataset: dataset, name: "name", field_name: "name", data_type: "string")
        end
        unless dataset.metrics.exists?(name: "total_revenue")
          create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
        end
        report.query_definition = {
          "dataset" => dataset.slug, "dimensions" => [ "name" ],
          "metrics" => [ "total_revenue" ],
          "sort" => [ { "field" => "name", "direction" => "asc" } ]
        }
      end
    end
  end
end
