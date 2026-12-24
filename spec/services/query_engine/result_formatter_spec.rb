require "rails_helper"

RSpec.describe QueryEngine::ResultFormatter do
  let(:pg) do
    config = ActiveRecord::Base.connection_db_config.configuration_hash
    PG.connect(dbname: config[:database], host: config[:host], user: config[:username]).tap do |conn|
      conn.type_map_for_results = PG::BasicTypeMapForResults.new(conn)
    end
  end

  after { pg.close }

  def format(sql)
    described_class.format(pg.exec_params(sql))
  end

  it "produces the typed columnar shape: columns with OIDs-derived types and row arrays" do
    formatted = format(<<~SQL)
      SELECT 7::int4 AS id, 12.5::numeric AS amount, 'item'::text AS name,
             true::bool AS active, '2026-01-02 03:04:05'::timestamp AS updated_at,
             '2026-01-02'::date AS day, NULL::int8 AS missing
    SQL

    expect(formatted[:columns]).to contain_exactly(
      { name: "id", type: "integer" },
      { name: "amount", type: "number" },
      { name: "name", type: "string" },
      { name: "active", type: "boolean" },
      { name: "updated_at", type: "datetime" },
      { name: "day", type: "date" },
      { name: "missing", type: "integer" }
    )
    expect(formatted[:row_count]).to eq(1)
    row = formatted[:rows].first
    expect(row[0]).to eq(7)
    expect(row[1]).to eq(12.5)
    expect(row[2]).to eq("item")
    expect(row[3]).to be(true)
    expect(row[4]).to be_a(String).and(start_with("2026-01-02T03:04:05"))
    expect(row[5]).to eq("2026-01-02")
    expect(row[6]).to be_nil
  end

  it "normalizes every row of a multi-row result" do
    formatted = format("SELECT n, n * 1.5::numeric AS half FROM (VALUES (1), (2)) AS v(n)")

    expect(formatted[:rows]).to eq([ [ 1, 1.5 ], [ 2, 3.0 ] ])
  end

  it "degrades unmapped OIDs to string without failing" do
    formatted = format("SELECT '{\"a\": 1}'::jsonb AS payload")

    expect(formatted[:columns]).to eq([ { name: "payload", type: "string" } ])
    expect(formatted[:rows].first.first).to be_a(String)
  end
end
