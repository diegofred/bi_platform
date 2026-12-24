# H-01 — Audit trail (plan §7.5 audit_events, §21.1): one row per audited
# action (sources, credentials, datasets, metrics, permissions/memberships,
# dashboards, exports), tenant-scoped by organization. user_id is nullable:
# every controller flow audited in H-01 carries the signed-in user, but
# background/system events may legitimately have none. metadata carries ids,
# names and counts only — the Recorder sanitizes it, so no credentials or raw
# query results can be persisted (AC 2).
class CreateAuditEvents < ActiveRecord::Migration[8.0]
  def change
    create_table :audit_events do |t|
      t.references :organization, null: false, foreign_key: true
      t.references :user, null: true, foreign_key: true
      t.string :action, null: false
      t.string :resource_type
      t.bigint :resource_id
      t.jsonb :metadata, null: false, default: {}
      t.datetime :created_at, null: false

      t.index [ :organization_id, :created_at ], name: "index_audit_events_on_organization_id_and_created_at"
      t.index [ :resource_type, :resource_id ], name: "index_audit_events_on_resource"
    end
  end
end
