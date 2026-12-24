# Q-04 — An execution record (plan §7.5 query_executions): the audit trail of
# one query attempt. The Executor writes exactly one row per attempt —
# succeeded or failed — so timeouts, row-cap truncations and authorization
# denials are queryable afterwards. Metadata carries only server-built
# context (limits, target, the parameterized SQL text): no credentials and
# no result payloads ever land here (plan §7.5).
class QueryExecution < ApplicationRecord
  STATUSES = %w[succeeded failed].freeze

  belongs_to :organization
  belongs_to :user
  belongs_to :dataset
  # R-01 — the Report model plus the foreign key landed; executions are now
  # attributable to the report they ran for (nil for ad-hoc dataset queries).
  belongs_to :report, optional: true

  enum :status, STATUSES.index_by(&:itself), validate: true

  validates :status, presence: true
  validates :started_at, presence: true
  validates :error_code, length: { maximum: 100 }

  # The organization is always derived server-side from the dataset
  # (plan §6.3), the same invariant every dataset-owned record carries.
  before_validation { self.organization_id = dataset.organization_id if dataset }
end
