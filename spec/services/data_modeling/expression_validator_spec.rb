require "rails_helper"

RSpec.describe DataModeling::ExpressionValidator do
  def errors_for(expression, siblings: [], self_name: "Calculated")
    described_class.errors_for(expression, siblings: siblings, self_name: self_name)
  end

  it "accepts arithmetic over metric references and numeric literals" do
    revenue = instance_double(Metric, name: "Revenue", expression: nil)
    cost = instance_double(Metric, name: "Cost", expression: nil)

    expect(errors_for("Revenue * 0.2", siblings: [ revenue ])).to be_empty
    expect(errors_for("(Revenue - Cost) / Revenue", siblings: [ revenue, cost ])).to be_empty
    expect(errors_for("-Revenue + 10 - 3", siblings: [ revenue ])).to be_empty
  end

  it "rejects unsupported characters and SQL syntax (injection negatives)" do
    injections = [
      "Revenue); DROP TABLE metrics; --",
      "SELECT * FROM metrics",
      "Revenue' OR '1'='1",
      "SUM(amount); DELETE FROM metrics",
      "Revenue /* comment */ + 1",
      "COUNT(*)",
      "Revenue; --",
      ""
    ]
    errors = injections.map { |injection| errors_for(injection) }

    expect(errors).to all(be_present)
  end

  it "rejects references to unknown metrics" do
    expect(errors_for("Nope * 2").join).to include("Nope")
  end

  it "rejects a self-reference" do
    expect(errors_for("Calculated + 1").join).to include("being defined")
  end

  it "resolves references case-insensitively" do
    revenue = instance_double(Metric, name: "Revenue", expression: nil)
    expect(errors_for("revenue * 2", siblings: [ revenue ])).to be_empty
  end

  it "detects a circular reference that returns to the metric being defined" do
    # B was saved (without validation) referencing C; defining C with an
    # expression that reaches B would close the loop.
    a = instance_double(Metric, name: "A", expression: "B * 2")
    b = instance_double(Metric, name: "B", expression: "C + 1")

    expect(errors_for("A + 1", siblings: [ a, b ], self_name: "C").join)
      .to include("circular")
  end

  it "does not flag a cycle among siblings that does not involve the new metric" do
    a = instance_double(Metric, name: "A", expression: "B * 2")
    b = instance_double(Metric, name: "B", expression: "A + 1")

    expect(errors_for("B + 1", siblings: [ a, b ], self_name: "C")).to be_empty
  end

  it "does not flag an acyclic reference chain" do
    a = instance_double(Metric, name: "A", expression: "B * 2")
    b = instance_double(Metric, name: "B", expression: nil)

    expect(errors_for("A + 1", siblings: [ a, b ], self_name: "C")).to be_empty
  end
end
