# S-01 — An immutable snapshot of a dataset definition (plan §7.3
# dataset_versions). Rows are append-only: once persisted, a version is
# read-only at the model level, so history can never be rewritten (AC 2:
# "old versions unchanged").
class DatasetVersion < ApplicationRecord
  belongs_to :organization
  belongs_to :dataset
  belongs_to :created_by, class_name: "User", optional: true

  validates :version, presence: true, numericality: { only_integer: true, greater_than: 0 }

  def readonly? = persisted?
end
