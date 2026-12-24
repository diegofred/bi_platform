# S-04 — Scheduled refresh bookkeeping (recorded default: scheduled refresh
# when refresh_interval is set). next_refresh_at is the dedup anchor of the
# self-rescheduling RefreshDatasetJob: a job that fires early re-enqueues at
# this timestamp instead of materializing, so at most one refresh chain per
# dataset exists even when a manual materialization runs in between.
class AddNextRefreshAtToDatasets < ActiveRecord::Migration[8.0]
  def change
    add_column :datasets, :next_refresh_at, :datetime
  end
end
