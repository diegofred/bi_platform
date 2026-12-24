require "rails_helper"

RSpec.describe QueryEngine::FilterBuilder do
  # The column expression is what SqlBuilder hands over: already resolved
  # from metadata and adapter-quoted. The builder only translates the
  # operator/value pair.
  def build(operator, value, data_type: nil, offset: 0, column: '"col"')
    described_class.build({ "field" => "col", "operator" => operator, "value" => value },
                          column_sql: column, data_type: data_type, offset: offset)
  end

  it "builds every §11.3 comparison operator as a bound comparison (AC 2)" do
    {
      "equals" => "=", "not_equals" => "<>", "greater_than" => ">",
      "greater_than_or_equal" => ">=", "less_than" => "<", "less_than_or_equal" => "<="
    }.each do |operator, sql_operator|
      fragment = build(operator, 5)

      expect(fragment.sql).to eq(%("col" #{sql_operator} $1))
      expect(fragment.binds).to eq([ 5 ])
    end
  end

  it "numbers placeholders from the caller's offset so fragments compose" do
    fragment = build("equals", "x", offset: 3)

    expect(fragment.sql).to eq(%("col" = $4))
    expect(fragment.binds).to eq([ "x" ])
  end

  it "builds between as two bounds (AC 2)" do
    fragment = build("between", [ 1, 10 ])

    expect(fragment.sql).to eq(%("col" BETWEEN $1 AND $2))
    expect(fragment.binds).to eq([ 1, 10 ])
  end

  it "builds in/not_in as bound value lists (AC 2)" do
    fragment = build("in", %w[a b c])

    expect(fragment.sql).to eq(%("col" IN ($1, $2, $3)))
    expect(fragment.binds).to eq(%w[a b c])

    fragment = build("not_in", [ 1, 2 ], offset: 2)

    expect(fragment.sql).to eq(%("col" NOT IN ($3, $4)))
    expect(fragment.binds).to eq([ 1, 2 ])
  end

  it "builds is_null/is_not_null without binds (AC 2)" do
    expect(build("is_null", nil).sql).to eq(%("col" IS NULL))
    expect(build("is_null", nil).binds).to be_empty
    expect(build("is_not_null", nil).sql).to eq(%("col" IS NOT NULL))
  end

  describe "contains (AC 2: quote/wildcard escaping)" do
    it "wraps the value in a bound ILIKE pattern" do
      fragment = build("contains", "completed", data_type: "string")

      expect(fragment.sql).to eq(%("col" ILIKE $1 ESCAPE '!'))
      expect(fragment.binds).to eq([ "%completed%" ])
    end

    it "escapes the LIKE wildcards so they match literally" do
      fragment = build("contains", "50%_off! \\x", data_type: "string")

      expect(fragment.binds.first).to eq("%50!%!_off!! \\x%")
    end

    it "keeps a hostile SQL fragment a bound value, never SQL text (AC 3)" do
      fragment = build("contains", "x'; DROP TABLE users; --", data_type: "string")

      expect(fragment.sql).not_to include("DROP")
      expect(fragment.binds.first).to include("DROP TABLE users")
    end
  end

  describe "temporal casts (Q-01/Q-03 split: strings validated, cast at build)" do
    it "casts date placeholders" do
      fragment = build("equals", "2026-01-01", data_type: "date")

      expect(fragment.sql).to eq(%("col" = $1::date))
      expect(fragment.binds).to eq([ "2026-01-01" ])
    end

    it "casts datetime placeholders" do
      fragment = build("greater_than", "2026-01-01 00:00", data_type: "datetime")

      expect(fragment.sql).to eq(%("col" > $1::timestamp))
    end

    it "casts every bound of a temporal between/in list" do
      fragment = build("between", %w[2026-01-01 2026-01-31], data_type: "date")
      expect(fragment.sql).to eq(%("col" BETWEEN $1::date AND $2::date))

      fragment = build("in", %w[2026-01-01 2026-01-02], data_type: "datetime")
      expect(fragment.sql).to eq(%("col" IN ($1::timestamp, $2::timestamp)))
    end
  end

  it "raises the stable unsupported_operator code for a non-allowlisted operator" do
    expect { build("regex", "x") }
      .to raise_error(QueryEngine::ResolutionError) { |error| expect(error.code).to eq(:unsupported_operator) }
  end

  it "re-checks the value shapes the Validator guarantees (defense in depth)" do
    expect { build("between", [ 1 ]) }.to raise_error(QueryEngine::ResolutionError) { |e|
      expect(e.code).to eq(:invalid_filter_value)
    }
    expect { build("in", "x") }.to raise_error(QueryEngine::ResolutionError) { |e|
      expect(e.code).to eq(:invalid_filter_value)
    }
    expect { build("is_null", "x") }.to raise_error(QueryEngine::ResolutionError) { |e|
      expect(e.code).to eq(:invalid_filter_value)
    }
    expect { build("contains", 5, data_type: "string") }.to raise_error(QueryEngine::ResolutionError) { |e|
      expect(e.code).to eq(:incompatible_value_type)
    }
    expect { build("contains", "x", data_type: "number") }.to raise_error(QueryEngine::ResolutionError) { |e|
      expect(e.code).to eq(:incompatible_value_type)
    }
  end
end
