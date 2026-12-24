require "rails_helper"

RSpec.describe QueryEngine::SqlBuilder do
  let(:organization) { create(:organization) }
  let(:dataset) { create(:dataset, :with_items_schema, organization: organization) }

  before do
    create(:dimension, dataset: dataset, name: "name", field_name: "name", data_type: "string")
    create(:dimension, dataset: dataset, name: "updated_at", field_name: "updated_at", data_type: "datetime")
    create(:dimension, dataset: dataset, name: "active", field_name: "active", data_type: "boolean")
    create(:metric, dataset: dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
    create(:metric, dataset: dataset, name: "transaction_count", field_name: "id", aggregation: "COUNT")
  end

  def build(payload)
    definition = QueryEngine::Definition.new(payload.reverse_merge("dataset" => dataset.slug))
    described_class.build(definition, organization: organization)
  end

  def code_for(payload)
    build(payload)
  rescue QueryEngine::ResolutionError => e
    e.code
  end

  # AC 1 — the §11.2 example shape: dimensions grouped, metric aggregated,
  # filter applied as a bind, sort and limit applied.
  it "builds the §11.2 example as one parameterized SELECT (AC 1)" do
    built = build("dimensions" => [ "name" ],
                  "metrics" => [ "total_revenue" ],
                  "filters" => [ { "field" => "name", "operator" => "equals", "value" => "completed" } ],
                  "sort" => [ { "field" => "total_revenue", "direction" => "desc" } ],
                  "limit" => 100)

    expect(built.sql).to eq(
      %(SELECT "name" AS "name", SUM("amount") AS "total_revenue" ) +
      %(FROM "analytics"."ds#{dataset.id}" WHERE "name" = $1 ) +
      %(GROUP BY "name" ORDER BY SUM("amount") DESC LIMIT $2)
    )
    expect(built.binds).to eq([ "completed", 100 ])
    expect(built.dataset).to eq(dataset)
  end

  it "omits GROUP BY when only dimensions are selected and aggregates over the whole table without them" do
    expect(build("dimensions" => [ "name" ]).sql)
      .to eq(%(SELECT "name" AS "name" FROM "analytics"."ds#{dataset.id}"))

    expect(build("metrics" => [ "total_revenue" ]).sql)
      .to eq(%(SELECT SUM("amount") AS "total_revenue" FROM "analytics"."ds#{dataset.id}"))
  end

  it "renders COUNT_DISTINCT as COUNT(DISTINCT column)" do
    create(:metric, dataset: dataset, name: "distinct_names", field_name: "name",
                    aggregation: "COUNT_DISTINCT")

    expect(build("metrics" => [ "distinct_names" ]).sql)
      .to include(%(COUNT(DISTINCT "name") AS "distinct_names"))
  end

  it "routes a metric filter to HAVING and a dimension filter to WHERE, numbering binds in order" do
    built = build("dimensions" => [ "name" ],
                  "metrics" => [ "total_revenue" ],
                  "filters" => [
                    { "field" => "name", "operator" => "equals", "value" => "completed" },
                    { "field" => "total_revenue", "operator" => "greater_than", "value" => 100 }
                  ])

    expect(built.sql).to include(%(WHERE "name" = $1 GROUP BY "name" HAVING SUM("amount") > $2))
    expect(built.binds).to eq([ "completed", 100 ])
  end

  it "builds every §11.3 operator end-to-end from the definition (AC 2)" do
    expect(build("dimensions" => [ "name" ],
                 "filters" => [ { "field" => "name", "operator" => "contains", "value" => "50%_x!" } ]).sql)
      .to include(%(WHERE "name" ILIKE $1 ESCAPE '!'))
    expect(build("dimensions" => [ "name" ],
                 "filters" => [ { "field" => "name", "operator" => "in", "value" => %w[a b] } ]).sql)
      .to include(%(WHERE "name" IN ($1, $2)))
    expect(build("dimensions" => [ "name" ],
                 "filters" => [ { "field" => "name", "operator" => "not_in", "value" => %w[a b] } ]).sql)
      .to include(%(WHERE "name" NOT IN ($1, $2)))
    expect(build("dimensions" => [ "updated_at" ],
                 "filters" => [ { "field" => "updated_at", "operator" => "between",
                                  "value" => %w[2026-01-01 2026-01-31] } ]).sql)
      .to include(%(WHERE "updated_at" BETWEEN $1::timestamp AND $2::timestamp))
    expect(build("dimensions" => [ "active" ],
                 "filters" => [ { "field" => "active", "operator" => "equals", "value" => true } ]).sql)
      .to include(%(WHERE "active" = $1))
    expect(build("dimensions" => [ "name" ],
                 "filters" => [ { "field" => "name", "operator" => "is_null", "value" => nil } ]).sql)
      .to include("WHERE \"name\" IS NULL")
    expect(build("dimensions" => [ "name" ],
                 "sort" => [ { "field" => "name", "direction" => "asc" } ]).sql)
      .to include(%(ORDER BY "name" ASC))
  end

  it "omits LIMIT when the definition has none" do
    expect(build("metrics" => [ "total_revenue" ]).sql).not_to include("LIMIT")
  end

  describe "calculated metrics" do
    before do
      create(:metric, dataset: dataset, name: "revenue_per_order", field_name: nil, aggregation: nil,
                      expression: "total_revenue / transaction_count")
    end

    it "renders the expression with each dependency's aggregate (AC 1)" do
      expect(build("metrics" => [ "revenue_per_order" ]).sql)
        .to include(%((SUM("amount")) / (COUNT("id")) AS "revenue_per_order"))
    end

    it "renders nested calculated dependencies transitively" do
      create(:metric, dataset: dataset, name: "doubled_revenue", field_name: nil, aggregation: nil,
                      expression: "revenue_per_order * 2")

      expect(build("metrics" => [ "doubled_revenue" ]).sql)
        .to include(%(((SUM("amount")) / (COUNT("id"))) * 2 AS "doubled_revenue"))
    end

    it "can be filtered and sorted through its rendered expression" do
      built = build("dimensions" => [ "name" ],
                    "metrics" => [ "revenue_per_order" ],
                    "filters" => [ { "field" => "revenue_per_order", "operator" => "greater_than", "value" => 5 } ],
                    "sort" => [ { "field" => "revenue_per_order", "direction" => "desc" } ])

      aggregate = %((SUM("amount")) / (COUNT("id")))
      expect(built.sql).to include(%(GROUP BY "name" HAVING #{aggregate} > $1 ORDER BY #{aggregate} DESC))
      expect(built.binds).to eq([ 5 ])
    end
  end

  describe "view datasets (live joins)" do
    let(:left_dataset) do
      create(:dataset, :with_schema, organization: organization, source_table_name: "orders",
                                     schema_columns: [
                                       { "name" => "id", "type" => "integer", "nullable" => false },
                                       { "name" => "amount", "type" => "integer", "nullable" => false },
                                       { "name" => "region_code", "type" => "text", "nullable" => false }
                                     ])
    end
    let(:right_dataset) do
      create(:dataset, :with_schema, organization: organization, source_table_name: "region_names",
                                     schema_columns: [
                                       { "name" => "id", "type" => "integer", "nullable" => false },
                                       { "name" => "label", "type" => "text", "nullable" => false }
                                     ])
    end
    let(:view_dataset) do
      create(:dataset, organization: organization, name: "Live sales",
                       materialization_strategy: "view",
                       definition: { "source_tables" => [ left_table.id, right_table.id ] })
    end

    # Plain methods, not lets: the example group stays under the
    # memoized-helpers limit and the tables are derived state anyway.
    def left_table
      DataTable.find(left_dataset.definition_source_table_ids.first)
    end

    def right_table
      DataTable.find(right_dataset.definition_source_table_ids.first)
    end

    before do
      create(:dataset_relationship, dataset: left_dataset, related_dataset: right_dataset,
                                    cardinality: "many_to_one", source_key: "id", target_key: "id")
      create(:dimension, dataset: view_dataset, name: "region_code", field_name: "region_code",
                         data_type: "string")
      create(:dimension, dataset: view_dataset, name: "label", field_name: "label", data_type: "string")
      create(:metric, dataset: view_dataset, name: "total_revenue", field_name: "amount", aggregation: "SUM")
    end

    it "qualifies columns with the join aliases and joins along the validated relationship (AC 1)" do
      built = build("dataset" => view_dataset.slug,
                    "dimensions" => [ "region_code" ],
                    "metrics" => [ "total_revenue" ],
                    "filters" => [ { "field" => "label", "operator" => "equals", "value" => "EMEA" } ])

      expect(built.sql).to eq(
        %(SELECT t0."region_code" AS "region_code", SUM(t0."amount") AS "total_revenue" ) +
        %(FROM "analytics"."dt#{left_table.id}" AS t0 ) +
        %(INNER JOIN "analytics"."dt#{right_table.id}" AS t1 ON t0."id" = t1."id" ) +
        %(WHERE t1."label" = $1 GROUP BY t0."region_code")
      )
      expect(built.binds).to eq([ "EMEA" ])
    end

    it "refuses a field whose name exists in more than one source table" do
      # The snapshot is immutable; the duplicate column is injected into the
      # recorded snapshot the way a re-discovery would present it.
      version = view_dataset.dataset_versions.find_by(version: view_dataset.current_version)
      snapshot = version.schema_snapshot
      snapshot["tables"].last["columns"] << { "name" => "amount", "type" => "integer", "nullable" => false }
      DatasetVersion.where(id: version.id).update_all(schema_snapshot: snapshot)

      expect(code_for("dataset" => view_dataset.slug, "metrics" => [ "total_revenue" ])).to eq(:ambiguous_field)
    end
  end

  describe "security shape (AC 3/AC 4)" do
    it "resolves identifiers from metadata only: a hostile field name raises, never becomes SQL" do
      expect(code_for("metrics" => [ "amount; DROP TABLE users" ])).to eq(:unknown_field)
      expect(code_for("dimensions" => [ "amount--x" ])).to eq(:unknown_field)
      expect(code_for("dataset" => "sales; DROP TABLE users", "metrics" => [ "total_revenue" ]))
        .to eq(:unknown_dataset)
    end

    it "keeps hostile filter values in the binds, out of the SQL text (AC 3)" do
      built = build("dimensions" => [ "name" ],
                    "filters" => [ { "field" => "name", "operator" => "equals",
                                     "value" => "x' OR '1'='1; DROP TABLE users; --" } ])

      expect(built.sql).not_to include("DROP")
      expect(built.sql).not_to include("OR '1'='1")
      expect(built.binds).to eq([ "x' OR '1'='1; DROP TABLE users; --" ])
    end

    it "is read-only by construction: a SELECT with no mutation keywords for any payload (AC 4)" do
      built = build("dimensions" => [ "name" ],
                    "metrics" => [ "total_revenue" ],
                    "filters" => [
                      { "field" => "name", "operator" => "contains", "value" => "'); INSERT INTO x --" },
                      { "field" => "total_revenue", "operator" => "between", "value" => [ 1, "2); DELETE FROM x" ] }
                    ],
                    "sort" => [ { "field" => "name", "direction" => "desc" } ],
                    "limit" => 10)

      expect(built.sql).to match(/\ASELECT\b/)
      expect(built.sql).not_to match(/INSERT|UPDATE|DELETE|DROP|ALTER|TRUNCATE|CREATE|GRANT|;/i)
    end

    it "rejects a sort direction outside the allowlist (defense in depth)" do
      expect(code_for("dimensions" => [ "name" ],
                      "sort" => [ { "field" => "name", "direction" => "sideways" } ]))
        .to eq(:invalid_sort_direction)
    end

    it "rejects an aggregation outside the §10.3 set (defense in depth)" do
      metric_update(create(:metric, dataset: dataset, name: "weird", field_name: "amount",
                                    aggregation: "SUM"), aggregation: "MEDIAN")

      expect(code_for("metrics" => [ "weird" ])).to eq(:unsupported_aggregation)
    end

    it "rejects a query with no dimensions and no metrics" do
      expect(code_for("dimensions" => [], "metrics" => [])).to eq(:empty_query)
    end

    it "passes every referenced field through the authorizer (Q-02 AC 3 kept in the path)" do
      authorizer = QueryEngine::FieldAuthorizer.new
      allow(authorizer).to receive(:field_authorized?).and_return(false)
      definition = QueryEngine::Definition.new(
        "dataset" => dataset.slug,
        "dimensions" => [ "name" ],
        "metrics" => [ "total_revenue" ],
        "filters" => [ { "field" => "name", "operator" => "equals", "value" => "x" } ],
        "sort" => [ { "field" => "total_revenue", "direction" => "desc" } ]
      )

      expect { described_class.build(definition, organization: organization, authorizer: authorizer) }
        .to raise_error(QueryEngine::ResolutionError) { |error| expect(error.code).to eq(:field_not_authorized) }
    end

    it "resolves the dataset inside the caller's organization only (T-02 rule)" do
      foreign = create(:dataset, :with_items_schema, organization: create(:organization))

      expect(code_for("dataset" => foreign.slug, "metrics" => [ "total_revenue" ])).to eq(:unknown_dataset)
    end
  end

  # Metrics are not instance-valid with a non-allowlisted aggregation, so
  # the defense-in-depth specs persist the hostile shape explicitly.
  def metric_update(metric, attributes)
    metric.class.where(id: metric.id).update_all(attributes.transform_keys(&:to_s))
    metric.reload
  end
end
