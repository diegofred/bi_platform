require "rails_helper"
require_relative "../../lib/performance/baseline"

# H-05 — the seeded benchmark (AC 1: dashboard queries complete within the
# recorded budget; AC 3: the statement timeout still cancels a pathological
# query). The suite runs the harness at a smaller documented volume to keep
# the suite fast; `bin/rails performance:baseline` records the authoritative
# 1M-row baseline for the README.
RSpec.describe Performance::Baseline do
  # One seeded run backs several assertions; splitting them would re-seed
  # and re-measure for no added coverage.
  # rubocop:disable RSpec/MultipleExpectations
  it "meets the p95 budget, records sync latency and cancels a pathological query" do
    result = described_class.run(rows: 50_000, runs: 5, budget_p95_ms: described_class::BUDGET_P95_MS)

    expect(result.rows).to eq(50_000)
    expect(result.budget_met).to be(true)
    expect(result.queries.keys)
      .to contain_exactly(:kpi_filtered_aggregate, :dimension_group_by, :filtered_dimension_group_by)
    result.queries.each_value do |latencies|
      expect(latencies[:p50_ms]).to be >= 0
      expect(latencies[:p95_ms]).to be < described_class::BUDGET_P95_MS
      expect(latencies[:rows_returned]).to be > 0
    end
    # The seed writes four region and four status values, decorrelated, so
    # both group-by shapes aggregate into four groups (proves the shapes
    # measure real grouped results, not empty or collapsed ones).
    expect(result.queries[:dimension_group_by][:rows_returned]).to eq(4)
    expect(result.queries[:filtered_dimension_group_by][:rows_returned]).to eq(4)
    expect(result.sync[:staged_rows]).to eq(described_class::SYNC_ROWS)
    expect(result.sync[:staging_insert_ms]).to be > 0
    expect(result.sync[:merge_publish_ms]).to be > 0
    expect(result.timeout[:cancelled]).to be(true)
    expect(result.timeout[:elapsed_ms]).to be < 5_000
  end
  # rubocop:enable RSpec/MultipleExpectations
end
