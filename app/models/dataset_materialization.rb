# S-04 — A materialization event (plan §7.3): the queryable record of one
# attempt to build or refresh a dataset's analytics table. Running events are
# created by DataModeling::DatasetBuilder before any DDL and folded into a
# terminal state afterwards, so a failed materialization is visible with a
# safe error and the previous analytics content (which the builder never
# touches on failure).
class DatasetMaterialization < ApplicationRecord
  STATUSES = %w[running succeeded failed].freeze

  belongs_to :organization
  belongs_to :dataset

  enum :status, STATUSES.index_by(&:itself), validate: true, default: "running"

  validates :dataset_version, numericality: { only_integer: true, greater_than: 0 }
  validates :error, length: { maximum: 2_000 }

  # The organization is always derived server-side from the dataset
  # (plan §6.3), the same invariant every dataset-owned record carries.
  before_validation { self.organization_id = dataset.organization_id if dataset }
end
