# D-05 — Outcome tracking for the async test_connection / discover_schema
# flows (plan §15.1). The jobs run after the request returns, so the result
# must be persisted for the UI to display it on the next load: the outcome
# and a safe, actionable error message per operation.
class AddOutcomeTrackingToDataSources < ActiveRecord::Migration[8.0]
  def change
    add_column :data_sources, :last_test_outcome, :string
    add_column :data_sources, :last_test_error, :text
    add_column :data_sources, :last_discovery_at, :datetime
    add_column :data_sources, :last_discovery_error, :text
  end
end
