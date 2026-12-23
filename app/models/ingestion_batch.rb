# I-02 — One ingestion run of a single table (plan §7.2 ingestion_batches).
# The lifecycle comes from SyncLifecycle; the partial unique index on active
# rows per data table is the DB-level lock that rejects a second sync of the
# same table while one is running (AC 1). error_details is sanitized
# (recursively) before persistence so failures never store credentials (AC 4).
class IngestionBatch < ApplicationRecord
  include SyncLifecycle

  belongs_to :organization
  belongs_to :data_source
  belongs_to :data_table
  belongs_to :sync_job

  # Tenant invariant (plan §6.3): a batch always belongs to the same
  # organization as its source, enforced here regardless of caller input.
  before_validation { self.organization_id = data_source.organization_id if data_source }

  validate :validate_same_data_source

  before_validation { sanitize_error_details }

  private

    def validate_same_data_source
      if data_table && data_table.data_source_id != data_source_id
        errors.add(:data_table, "belongs to another data source")
      end
      if sync_job && sync_job.data_source_id != data_source_id
        errors.add(:sync_job, "belongs to another data source")
      end
    end

    def sanitize_error_details
      credentials = data_source&.credentials
      secrets = credentials.is_a?(Hash) ? credentials.values.map(&:to_s) : []
      self.error_details = deep_sanitize(error_details || {}, secrets)
    end

    def deep_sanitize(value, secrets)
      case value
      when String then Connectors::ConnectionGuard.sanitize(value, secrets: secrets)
      when Hash then value.transform_values { |item| deep_sanitize(item, secrets) }
      when Array then value.map { |item| deep_sanitize(item, secrets) }
      else value
      end
    end
end
