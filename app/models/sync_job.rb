# I-02 — One sync run of a data source (plan §7.2 sync_jobs). The lifecycle
# (statuses, transitions, timestamps) comes from SyncLifecycle; the partial
# unique index on active rows per data source is the DB-level lock that
# rejects a second sync while one is running (AC 1). error_summary is
# sanitized before persistence so connector failures never store credentials
# (AC 4).
class SyncJob < ApplicationRecord
  include SyncLifecycle

  belongs_to :organization
  belongs_to :data_source

  # Tenant invariant (plan §6.3): a sync job always belongs to the same
  # organization as its source, enforced here regardless of caller input.
  before_validation { self.organization_id = data_source.organization_id if data_source }

  before_validation do
    if error_summary.present?
      self.error_summary = Connectors::ConnectionGuard.sanitize(error_summary, secrets: credential_values)
    end
  end

  private

    def credential_values
      credentials = data_source&.credentials
      credentials.is_a?(Hash) ? credentials.values.map(&:to_s) : []
    end
end
