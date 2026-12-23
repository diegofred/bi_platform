FactoryBot.define do
  factory :dataset do
    organization
    sequence(:name) { |n| "Dataset #{n}" }
    description { "Modeled data" }
    definition { {} }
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
