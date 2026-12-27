# This file should ensure the existence of records required to run the application in every environment (production,
# development, test). The code here should be idempotent so that it can be executed at any point in every environment.
# The data can then be loaded with the bin/rails db:seed command (or created alongside the database with db:setup).

# Dev convenience login (H-07 follow-up): a local owner account with its own
# organization, so `bin/rails db:seed` gives a working session without going
# through registration. Idempotent: re-running the seed never duplicates.
# Password is a documented development-only value — never seed real users.
if Rails.env.local?
  require "csv"

  user = User.find_or_create_by!(email_address: "owner@bi.local") do |u|
    u.password = "dev-password-1"
  end
  organization = Organization.find_or_create_by!(name: "Dev Organization")
  Membership.find_or_create_by!(organization: organization, user: user) do |m|
    m.role = "owner"
    m.status = "active"
  end

  # SD-02 — sample CSV data source ingested through the real I-06/I-04
  # pipeline (§9): the committed sample file is stored through CsvUploadStore
  # exactly like the upload controller does, the configuration carries the
  # token, original filename and derived table name, and
  # CsvUploadIngestionJob drives discovery, selection and the I-04 sync. The
  # queue adapter is switched to :inline for the duration so seeding never
  # relies on a running Sidekiq; the uploaded file is deleted by the
  # pipeline's terminal-batch cleanup hook (I-06 AC 3).
  #
  # Idempotent (SD-02 AC 1): when the derived DataTable already exists and
  # its analytics table holds every CSV row, ingestion is skipped — no new
  # file copy, IngestionBatch or SyncJob. The committed sample file is
  # deterministic, so a re-seed never needs a re-sync.
  sample_csv = Rails.root.join("db/seeds_data/sales_transactions.csv")
  table_name = Connectors::Csv.derive_table_name("sales_transactions.csv")
  source = organization.data_sources.find_or_create_by!(name: "Sample Sales CSV") do |ds|
    ds.adapter_type = "csv"
  end

  data_table = source.data_tables.find_by(table_name: table_name)
  csv_row_count = CSV.foreach(sample_csv).count - 1
  analytics_name = data_table ? Ingestion::SchemaManager.analytics_table_name(data_table) : nil
  analytics_row_count = if analytics_name && Ingestion::SchemaManager.table_exists?(analytics_name)
    ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM #{Ingestion::SchemaManager.quoted_table_name(analytics_name)}"
    ).to_i
  else
    0
  end

  if data_table.nil? || analytics_row_count != csv_row_count
    token = CsvUploadStore.store(File.open(sample_csv, "rb"))
    source.update!(
      configuration: source.configuration.merge(
        "file_token" => token,
        "original_filename" => "sales_transactions.csv",
        "table_name" => table_name
      )
    )
    previous_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :inline
    begin
      CsvUploadIngestionJob.perform_now(organization.id, source.id, user.id)
    ensure
      ActiveJob::Base.queue_adapter = previous_adapter
    end
  end

  # SD-03 — the demo semantic model (§9): a dataset "Sales (sample)" over the
  # SD-02 DataTable, materialized synchronously (MaterializeDatasetJob — the
  # S-04 recorded default), with the four dimensions and three metrics the
  # manual's chart examples build on.
  #
  # Idempotent (SD-03 AC 3): the dataset is found by name, so its definition
  # never changes after creation (no new DatasetVersion on a re-seed), and
  # dimensions/metrics are found by name within the dataset. Re-
  # materialization is skipped when the dataset is already active and its
  # analytics table holds every source row, so a re-seed records no extra
  # DatasetMaterialization event either.
  data_table = source.data_tables.find_by(table_name: table_name)
  raise "SD-03 seed: the sample DataTable #{table_name.inspect} is missing" if data_table.nil?

  dataset = organization.datasets.find_or_create_by!(name: "Sales (sample)") do |d|
    d.definition = { "source_tables" => [ data_table.id ] }
    d.created_by = user
  end

  {
    "Region" => [ "region", "string" ],
    "Category" => [ "category", "string" ],
    "Product" => [ "product", "string" ],
    "Order date" => [ "order_date", "date" ]
  }.each_with_index do |(name, (field_name, data_type)), position|
    dataset.dimensions.find_or_create_by!(name: name) do |dimension|
      dimension.field_name = field_name
      dimension.data_type = data_type
      dimension.position = position
    end
  end

  {
    "Revenue" => [ "amount", "SUM", "number" ],
    "Units" => [ "units", "SUM", "number" ],
    "Orders" => [ "order_id", "COUNT", "number" ]
  }.each do |name, (field_name, aggregation, format)|
    dataset.metrics.find_or_create_by!(name: name) do |metric|
      metric.field_name = field_name
      metric.aggregation = aggregation
      metric.format = format
    end
  end

  dataset_table = "analytics.ds#{dataset.id}"
  dataset_row_count = if Ingestion::SchemaManager.table_exists?(dataset_table)
    ActiveRecord::Base.connection.select_value(
      "SELECT count(*) FROM #{Ingestion::SchemaManager.quoted_table_name(dataset_table)}"
    ).to_i
  else
    0
  end

  MaterializeDatasetJob.perform_now(organization.id, dataset.id) if !dataset.active? || dataset_row_count != csv_row_count
end
