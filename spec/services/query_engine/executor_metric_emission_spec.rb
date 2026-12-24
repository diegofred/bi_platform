require "rails_helper"

# H-02 AC 4 — the §21.2 metrics are emitted on the real query path, against
# the same local-database fixture the Q-04 executor specs use, so the
# emission points are proven where they actually run.
RSpec.describe QueryEngine::Executor do
  let(:organization) { create(:organization) }
  let(:user) { create(:user) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  before do
    create(:membership, user: user, organization: organization, role: "analyst")
    create(:dimension, dataset: dataset, name: "name", field_name: "name", data_type: "string")
    create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
    dataset.update!(status: "active")
    materialize_fixture_table!
  end

  after do
    fixture_connection.exec(
      "DROP TABLE IF EXISTS #{Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")}"
    )
    fixture_connection.close
    @fixture_connection = nil
  end

  def fixture_connection
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    @fixture_connection ||= PG.connect(dbname: config[:database], host: config[:host],
                                       user: config[:username])
  end

  def materialize_fixture_table!
    qualified = Ingestion::SchemaManager.quoted_table_name("analytics.ds#{dataset.id}")
    fixture_connection.exec("CREATE SCHEMA IF NOT EXISTS analytics")
    fixture_connection.exec("DROP TABLE IF EXISTS #{qualified}")
    fixture_connection.exec(<<~SQL)
      CREATE TABLE #{qualified} (
        id integer PRIMARY KEY,
        name text NOT NULL,
        amount integer NOT NULL,
        active boolean NOT NULL,
        updated_at timestamp NOT NULL
      )
    SQL
    5.times do |i|
      fixture_connection.exec_params(
        "INSERT INTO #{qualified} VALUES ($1, $2, $3, $4, $5)",
        [ i + 1, "item #{i + 1}", (i + 1) * 10, i.even?, Time.utc(2026, 1, 1) ]
      )
    end
  end

  def run_query(user_for_query = user)
    definition = QueryEngine::Definition.new(
      "dataset" => dataset.slug, "dimensions" => [ "name" ], "metrics" => [ "total_revenue" ]
    )
    described_class.execute_definition(
      definition, organization: organization, user: user_for_query,
      authorizer: QueryEngine::PolicyAuthorizer.new(user_for_query)
    )
  end

  it "emits the query duration on a live execution and a miss, then a hit from the cache" do
    events = capture_metric_events { run_query }

    duration = metric_event(events, "query.duration_ms")
    expect(duration[:value]).to be_a(Numeric)
    expect(duration[:labels]).to include("organization_id" => organization.id.to_s,
                                         "dataset_id" => dataset.id.to_s, "status" => "succeeded")
    expect(metric_event(events, "query.cache_miss")[:value]).to eq(1)

    events = capture_metric_events { run_query }
    expect(metric_event(events, "query.cache_hit")[:value]).to eq(1)
  end

  it "emits a failure event with the stable error code when a query is denied" do
    outsider = create(:user)

    events = capture_metric_events do
      expect { run_query(outsider) }.to raise_error(QueryEngine::ExecutionError)
    end

    failure = metric_event(events, "query.failed")
    expect(failure[:value]).to eq(1)
    expect(failure[:labels]).to include("code" => "dataset_not_authorized")
  end
end
