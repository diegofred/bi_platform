# D-05 — A table discovered on a data source (plan §7.2 data_tables).
# Discovery (DiscoverDataSourceSchemaJob) creates and refreshes rows; the
# columns_metadata JSONB carries the connector's column descriptions.
class DataTable < ApplicationRecord
  belongs_to :organization
  belongs_to :data_source

  validates :table_name, presence: true
  validates :display_name, length: { maximum: 200 }

  # Tenant invariant (plan §6.3): a discovery row always belongs to the same
  # organization as its source, enforced here regardless of caller input.
  before_validation { self.organization_id = data_source.organization_id }

  # Full refresh of the metadata from a discovery result; identity is
  # (data_source, table_name), backed by the unique index.
  def refresh_from!(description)
    self.columns_metadata = description[:columns]
    self.display_name ||= description[:name].to_s.tr("_", " ")
    save!
  end
end
