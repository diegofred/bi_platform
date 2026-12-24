FactoryBot.define do
  factory :query_execution do
    user
    dataset
    status { "succeeded" }
    started_at { Time.current }
    completed_at { Time.current }
    duration_ms { 10 }
    rows_returned { 0 }
    cache_hit { false }
    metadata { {} }
  end
end
