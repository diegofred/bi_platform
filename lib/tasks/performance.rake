# frozen_string_literal: true

require_relative "../performance/baseline"

# H-05 — the performance baseline (handoff §3–6 H-05). Seeds a benchmark
# analytics table at the documented volume (recorded decision default of
# plan §25.2 #2: 1M rows per org/table until the owner provides numbers),
# measures dashboard-query latency (p95 budget: 2s locally), sync latency
# (staging insert + primary-key merge publish) and the Q-04 statement-timeout
# regression, then prints the recorded numbers for the README baseline.
#
# The task fails (exit 1) when the p95 budget is not met, so a regression
# surfaces in the run output instead of silently re-recording a worse
# baseline.
namespace :performance do
  desc "Seed the benchmark volume and record the query/sync latency baseline (H-05)"
  task baseline: :environment do
    puts "Seeding and measuring (1M rows, 10 runs per query shape)..."
    result = Performance::Baseline.run

    puts
    puts "Performance baseline (rows=#{result.rows}, runs=#{result.runs})"
    puts "  seed:                #{result.sync[:seed_ms].round} ms"
    result.queries.each do |shape, latencies|
      puts "  query #{shape.to_s.tr('_', ' ').ljust(30)} p50=#{latencies[:p50_ms].round}ms p95=#{latencies[:p95_ms].round}ms rows=#{latencies[:rows_returned]}"
      puts "    runs_ms: #{latencies[:runs_ms].join(', ')}  first_row: #{latencies[:first_row].inspect}"
    end
    puts "  sync staging insert  #{result.sync[:staging_insert_ms].round} ms (#{result.sync[:staged_rows]} rows)"
    puts "  sync merge publish   #{result.sync[:merge_publish_ms].round} ms"
    puts "  timeout regression   pathological query cancelled after #{result.timeout[:elapsed_ms].round} ms " \
           "(timeout #{result.timeout[:timeout_ms]} ms)"
    puts "  budget p95           #{result.budget_p95_ms} ms -> #{result.budget_met ? 'MET' : 'EXCEEDED'}"

    abort "performance baseline FAILED: p95 exceeded the #{result.budget_p95_ms}ms budget" unless result.budget_met
  end
end
