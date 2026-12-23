# frozen_string_literal: true

# Aggregates the quality gates of the CI baseline (handoff item F-02):
# lint, tests and security scans. Runs each gate even if an earlier one
# fails, then exits non-zero if any gate failed.
namespace :quality do
  gates = {
    rubocop: %w[bundle exec rubocop],
    rspec: %w[bundle exec rspec],
    brakeman: %w[bundle exec brakeman --quiet --no-summary],
    bundler_audit: %w[bundle exec bundler-audit check --update]
  }

  desc "Run rubocop, rspec, brakeman and bundler-audit (the CI gates)"
  task all: :environment do
    results = gates.map do |name, cmd|
      puts "\n== #{name} =="
      success = system(*cmd)
      puts "#{name}: #{success ? 'OK' : 'FAILED'}"
      [ name, success ]
    end

    failed = results.reject(&:last).map(&:first)
    exit 1 unless failed.empty?
  end
end
