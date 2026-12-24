# H-01 — Audit event (plan §7.5 audit_events): the tenant-scoped trail of
# sensitive actions (§21.1). Rows are written only through Audit::Recorder —
# there is no user-facing CRUD for this resource, so the T-04 request-level
# harness does not apply; isolation is guaranteed by the Recorder, which
# always derives organization from the server-side context (never from
# client input) and by the model's presence validation.
class AuditEvent < ApplicationRecord
  belongs_to :organization
  belongs_to :user, optional: true

  validates :action, presence: true

  scope :recent, -> { order(created_at: :desc, id: :desc) }
end
