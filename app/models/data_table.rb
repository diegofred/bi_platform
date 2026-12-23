# D-05 — A table discovered on a data source (plan §7.2 data_tables).
# Discovery (DiscoverDataSourceSchemaJob) creates and refreshes rows; the
# columns_metadata JSONB carries the connector's column descriptions.
#
# I-01 — Per-table sync strategy configuration: each selected table carries a
# sync_strategy (full_refresh or incremental), a sync_configuration JSONB
# (cursor column for incremental) and primary_key_metadata. This is the
# validated configuration contract the ingestion pipeline (I-02/I-04/I-05)
# consumes; nothing here executes a sync.
class DataTable < ApplicationRecord
  SYNC_STRATEGIES = %w[full_refresh incremental].freeze

  belongs_to :organization
  belongs_to :data_source

  enum :sync_strategy, SYNC_STRATEGIES.index_by(&:itself), validate: true, default: "full_refresh"

  validates :table_name, presence: true
  validates :display_name, length: { maximum: 200 }
  validate :validate_sync_configuration

  # Tenant invariant (plan §6.3): a discovery row always belongs to the same
  # organization as its source, enforced here regardless of caller input.
  before_validation { self.organization_id = data_source.organization_id }

  # Configuration is stored with string keys and never carries a blank cursor
  # column, so "incremental without a value" and "full refresh" are the same
  # clean state on disk.
  before_validation do
    config = (sync_configuration || {}).stringify_keys
    config.delete("cursor_column") if config["cursor_column"].blank?
    self.sync_configuration = config
  end

  # Full refresh of the metadata from a discovery result; identity is
  # (data_source, table_name), backed by the unique index.
  def refresh_from!(description)
    self.columns_metadata = description[:columns]
    self.display_name ||= description[:name].to_s.tr("_", " ")
    prune_stale_sync_configuration!
    save!
  end

  # The column names the connector reported for this table; the sync
  # configuration is validated against them (I-01 AC 1).
  def column_names
    columns_metadata.map { |column| column["name"] }
  end

  # The configured incremental cursor column (nil for full refresh).
  def cursor_column
    sync_configuration["cursor_column"]
  end

  private

    # A discovery refresh must never fail, and the pipeline must never read a
    # cursor that no longer exists, because the source dropped a column: stale
    # configuration references are pruned, and an incremental strategy that
    # lost its cursor falls back to full refresh until it is reconfigured.
    def prune_stale_sync_configuration!
      names = column_names
      config = (sync_configuration || {}).stringify_keys
      config.delete("cursor_column") if config["cursor_column"].present? && names.exclude?(config["cursor_column"])
      self.sync_configuration = config
      self.primary_key_metadata = Array(primary_key_metadata).select { |name| names.include?(name) }
      self.sync_strategy = "full_refresh" if incremental? && cursor_column.blank?
    end

    def validate_sync_configuration
      if incremental?
        if cursor_column.blank?
          errors.add(:sync_configuration, "must include a cursor column for incremental sync")
        elsif column_names.exclude?(cursor_column)
          errors.add(:sync_configuration, "cursor column \"#{cursor_column}\" is not a column of this table")
        end
      elsif cursor_column.present?
        errors.add(:sync_configuration, "must not include a cursor column for full refresh")
      end

      Array(primary_key_metadata).each do |name|
        next if column_names.include?(name)

        errors.add(:primary_key_metadata, "\"#{name}\" is not a column of this table")
      end
    end
end
