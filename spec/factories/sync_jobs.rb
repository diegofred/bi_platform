FactoryBot.define do
  factory :sync_job do
    data_source
    status { "pending" }
  end

  factory :ingestion_batch do
    data_source
    data_table { association :data_table, data_source: data_source }
    sync_job { association :sync_job, data_source: data_source }
    status { "pending" }
  end
end
