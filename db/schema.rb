# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_25_010000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "audit_events", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "user_id"
    t.string "action", null: false
    t.string "resource_type"
    t.bigint "resource_id"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.index ["organization_id", "created_at"], name: "index_audit_events_on_organization_id_and_created_at"
    t.index ["organization_id"], name: "index_audit_events_on_organization_id"
    t.index ["resource_type", "resource_id"], name: "index_audit_events_on_resource"
    t.index ["user_id"], name: "index_audit_events_on_user_id"
  end

  create_table "dashboard_widgets", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "dashboard_id", null: false
    t.bigint "report_id"
    t.integer "position", default: 0, null: false
    t.integer "width", default: 6, null: false
    t.integer "height", default: 4, null: false
    t.jsonb "visualization_overrides", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["dashboard_id", "position"], name: "index_dashboard_widgets_on_dashboard_id_and_position"
    t.index ["dashboard_id"], name: "index_dashboard_widgets_on_dashboard_id"
    t.index ["id", "organization_id"], name: "index_dashboard_widgets_on_id_and_organization_id", unique: true
    t.index ["organization_id"], name: "index_dashboard_widgets_on_organization_id"
    t.index ["report_id"], name: "index_dashboard_widgets_on_report_id"
  end

  create_table "dashboards", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.string "name", null: false
    t.text "description"
    t.jsonb "layout", default: {}, null: false
    t.jsonb "filters_configuration", default: {}, null: false
    t.string "visibility", default: "members", null: false
    t.bigint "created_by_id"
    t.bigint "updated_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_dashboards_on_created_by_id"
    t.index ["id", "organization_id"], name: "index_dashboards_on_id_and_organization_id", unique: true
    t.index ["organization_id", "name"], name: "index_dashboards_on_organization_id_and_name"
    t.index ["organization_id"], name: "index_dashboards_on_organization_id"
    t.index ["updated_by_id"], name: "index_dashboards_on_updated_by_id"
  end

  create_table "data_sources", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.string "name", null: false
    t.string "adapter_type", null: false
    t.jsonb "configuration", default: {}, null: false
    t.text "credentials_ciphertext"
    t.string "status", default: "active", null: false
    t.datetime "last_tested_at"
    t.datetime "last_synced_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "last_test_outcome"
    t.text "last_test_error"
    t.datetime "last_discovery_at"
    t.text "last_discovery_error"
    t.index ["organization_id"], name: "index_data_sources_on_organization_id"
    t.check_constraint "adapter_type::text = ANY (ARRAY['postgresql'::character varying, 'mysql'::character varying, 'rest_api'::character varying, 'csv'::character varying, 'xlsx'::character varying]::text[])", name: "data_sources_adapter_type_check"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying, 'disabled'::character varying]::text[])", name: "data_sources_status_check"
  end

  create_table "data_tables", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "data_source_id", null: false
    t.string "schema_name"
    t.string "table_name", null: false
    t.string "display_name"
    t.jsonb "columns_metadata", default: [], null: false
    t.boolean "selected_for_ingestion", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "primary_key_metadata", default: [], null: false
    t.string "sync_strategy", default: "full_refresh", null: false
    t.jsonb "sync_configuration", default: {}, null: false
    t.index ["data_source_id", "table_name"], name: "index_data_tables_on_data_source_and_table_name", unique: true
    t.index ["data_source_id"], name: "index_data_tables_on_data_source_id"
    t.index ["organization_id"], name: "index_data_tables_on_organization_id"
  end

  create_table "dataset_materializations", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "dataset_id", null: false
    t.integer "dataset_version", null: false
    t.string "status", default: "running", null: false
    t.integer "records_written"
    t.text "error"
    t.datetime "started_at"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["dataset_id", "created_at"], name: "index_dataset_materializations_on_dataset_and_time"
    t.index ["dataset_id"], name: "index_dataset_materializations_on_dataset_id"
    t.index ["organization_id"], name: "index_dataset_materializations_on_organization_id"
  end

  create_table "dataset_relationships", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "dataset_id", null: false
    t.bigint "related_dataset_id", null: false
    t.string "relationship_type", default: "foreign_key", null: false
    t.string "source_key", null: false
    t.string "target_key", null: false
    t.string "cardinality", null: false
    t.string "status", default: "active", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["dataset_id", "related_dataset_id", "source_key", "target_key"], name: "index_dataset_relationships_unique_keys", unique: true
    t.index ["dataset_id", "related_dataset_id"], name: "index_dataset_relationships_unique_active_path", unique: true, where: "((status)::text = 'active'::text)"
    t.index ["dataset_id"], name: "index_dataset_relationships_on_dataset_id"
    t.index ["organization_id"], name: "index_dataset_relationships_on_organization_id"
    t.index ["related_dataset_id"], name: "index_dataset_relationships_on_related_dataset_id"
  end

  create_table "dataset_versions", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "dataset_id", null: false
    t.integer "version", null: false
    t.jsonb "definition_snapshot", default: {}, null: false
    t.jsonb "schema_snapshot", default: {}, null: false
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_dataset_versions_on_created_by_id"
    t.index ["dataset_id", "version"], name: "index_dataset_versions_on_dataset_id_and_version", unique: true
    t.index ["dataset_id"], name: "index_dataset_versions_on_dataset_id"
    t.index ["organization_id"], name: "index_dataset_versions_on_organization_id"
  end

  create_table "datasets", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.string "name", null: false
    t.string "slug", null: false
    t.text "description"
    t.jsonb "definition", default: {}, null: false
    t.string "materialization_strategy", default: "materialized_table", null: false
    t.integer "refresh_interval"
    t.string "status", default: "draft", null: false
    t.integer "current_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "next_refresh_at"
    t.index ["id", "organization_id"], name: "index_datasets_on_id_and_organization_id", unique: true
    t.index ["organization_id", "slug"], name: "index_datasets_on_organization_id_and_slug", unique: true
    t.index ["organization_id"], name: "index_datasets_on_organization_id"
  end

  create_table "dimensions", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "dataset_id", null: false
    t.string "name", null: false
    t.string "field_name", null: false
    t.string "data_type", null: false
    t.boolean "filterable", default: true, null: false
    t.boolean "groupable", default: true, null: false
    t.string "display_format"
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["dataset_id", "name"], name: "index_dimensions_on_dataset_id_and_name", unique: true
    t.index ["dataset_id"], name: "index_dimensions_on_dataset_id"
    t.index ["organization_id"], name: "index_dimensions_on_organization_id"
  end

  create_table "ingestion_batches", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "data_source_id", null: false
    t.bigint "data_table_id", null: false
    t.bigint "sync_job_id", null: false
    t.string "status", default: "pending", null: false
    t.datetime "started_at"
    t.datetime "completed_at"
    t.jsonb "source_cursor", default: {}, null: false
    t.integer "records_read", default: 0, null: false
    t.integer "records_written", default: 0, null: false
    t.integer "records_rejected", default: 0, null: false
    t.string "checksum"
    t.jsonb "error_details", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["data_source_id"], name: "index_ingestion_batches_on_data_source_id"
    t.index ["data_table_id"], name: "index_ingestion_batches_on_active_data_table", unique: true, where: "((status)::text = ANY ((ARRAY['pending'::character varying, 'running'::character varying])::text[]))"
    t.index ["data_table_id"], name: "index_ingestion_batches_on_data_table_id"
    t.index ["organization_id"], name: "index_ingestion_batches_on_organization_id"
    t.index ["sync_job_id"], name: "index_ingestion_batches_on_sync_job_id"
  end

  create_table "memberships", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "user_id", null: false
    t.string "role", null: false
    t.string "status", default: "active", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["organization_id", "user_id"], name: "index_memberships_on_organization_id_and_user_id", unique: true
    t.index ["organization_id"], name: "index_memberships_on_organization_id"
    t.index ["user_id"], name: "index_memberships_on_user_id"
    t.check_constraint "role::text = ANY (ARRAY['owner'::character varying, 'admin'::character varying, 'analyst'::character varying, 'viewer'::character varying]::text[])", name: "memberships_role_check"
  end

  create_table "metrics", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "dataset_id", null: false
    t.string "name", null: false
    t.string "field_name"
    t.string "aggregation"
    t.text "expression"
    t.string "format"
    t.boolean "is_active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["dataset_id", "name"], name: "index_metrics_on_dataset_id_and_name", unique: true
    t.index ["dataset_id"], name: "index_metrics_on_dataset_id"
    t.index ["organization_id"], name: "index_metrics_on_organization_id"
  end

  create_table "organizations", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.jsonb "settings", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["slug"], name: "index_organizations_on_slug", unique: true
  end

  create_table "query_executions", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "user_id", null: false
    t.bigint "dataset_id", null: false
    t.bigint "report_id"
    t.string "status", null: false
    t.datetime "started_at", null: false
    t.datetime "completed_at"
    t.integer "duration_ms"
    t.integer "rows_returned"
    t.boolean "cache_hit", default: false, null: false
    t.string "error_code"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["dataset_id"], name: "index_query_executions_on_dataset_id"
    t.index ["organization_id"], name: "index_query_executions_on_organization_id"
    t.index ["report_id"], name: "index_query_executions_on_report_id"
    t.index ["started_at"], name: "index_query_executions_on_started_at"
    t.index ["status"], name: "index_query_executions_on_status"
    t.index ["user_id"], name: "index_query_executions_on_user_id"
  end

  create_table "reports", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "dataset_id", null: false
    t.string "name", null: false
    t.text "description"
    t.jsonb "query_definition", default: {}, null: false
    t.string "visualization_type", default: "table", null: false
    t.jsonb "visualization_options", default: {}, null: false
    t.string "status", default: "active", null: false
    t.integer "dataset_version"
    t.bigint "created_by_id"
    t.bigint "updated_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_reports_on_created_by_id"
    t.index ["dataset_id"], name: "index_reports_on_dataset_id"
    t.index ["id", "organization_id"], name: "index_reports_on_id_and_organization_id", unique: true
    t.index ["organization_id", "name"], name: "index_reports_on_organization_id_and_name"
    t.index ["organization_id"], name: "index_reports_on_organization_id"
    t.index ["updated_by_id"], name: "index_reports_on_updated_by_id"
  end

  create_table "sessions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "ip_address"
    t.string "user_agent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "sync_jobs", force: :cascade do |t|
    t.bigint "organization_id", null: false
    t.bigint "data_source_id", null: false
    t.string "status", default: "pending", null: false
    t.datetime "started_at"
    t.datetime "completed_at"
    t.integer "records_read", default: 0, null: false
    t.integer "records_written", default: 0, null: false
    t.integer "records_rejected", default: 0, null: false
    t.text "error_summary"
    t.jsonb "metadata", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["data_source_id"], name: "index_sync_jobs_on_active_data_source", unique: true, where: "((status)::text = ANY ((ARRAY['pending'::character varying, 'running'::character varying])::text[]))"
    t.index ["data_source_id"], name: "index_sync_jobs_on_data_source_id"
    t.index ["organization_id"], name: "index_sync_jobs_on_organization_id"
  end

  create_table "users", force: :cascade do |t|
    t.string "email_address", null: false
    t.string "password_digest", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email_address"], name: "index_users_on_email_address", unique: true
  end

  add_foreign_key "audit_events", "organizations"
  add_foreign_key "audit_events", "users"
  add_foreign_key "dashboard_widgets", "dashboards"
  add_foreign_key "dashboard_widgets", "dashboards", column: ["dashboard_id", "organization_id"], primary_key: ["id", "organization_id"], name: "fk_dashboard_widgets_dashboard_same_org"
  add_foreign_key "dashboard_widgets", "reports", column: ["report_id", "organization_id"], primary_key: ["id", "organization_id"], name: "fk_dashboard_widgets_report_same_org"
  add_foreign_key "dashboard_widgets", "reports", on_delete: :nullify
  add_foreign_key "dashboards", "organizations"
  add_foreign_key "dashboards", "users", column: "created_by_id"
  add_foreign_key "dashboards", "users", column: "updated_by_id"
  add_foreign_key "data_sources", "organizations"
  add_foreign_key "data_tables", "data_sources"
  add_foreign_key "data_tables", "organizations"
  add_foreign_key "dataset_materializations", "datasets"
  add_foreign_key "dataset_materializations", "organizations"
  add_foreign_key "dataset_relationships", "datasets"
  add_foreign_key "dataset_relationships", "datasets", column: "related_dataset_id"
  add_foreign_key "dataset_relationships", "datasets", column: ["dataset_id", "organization_id"], primary_key: ["id", "organization_id"], name: "fk_dataset_relationships_source_same_org"
  add_foreign_key "dataset_relationships", "datasets", column: ["related_dataset_id", "organization_id"], primary_key: ["id", "organization_id"], name: "fk_dataset_relationships_target_same_org"
  add_foreign_key "dataset_relationships", "organizations"
  add_foreign_key "dataset_versions", "datasets"
  add_foreign_key "dataset_versions", "organizations"
  add_foreign_key "dataset_versions", "users", column: "created_by_id"
  add_foreign_key "datasets", "organizations"
  add_foreign_key "dimensions", "datasets"
  add_foreign_key "dimensions", "organizations"
  add_foreign_key "ingestion_batches", "data_sources"
  add_foreign_key "ingestion_batches", "data_tables"
  add_foreign_key "ingestion_batches", "organizations"
  add_foreign_key "ingestion_batches", "sync_jobs"
  add_foreign_key "memberships", "organizations"
  add_foreign_key "memberships", "users"
  add_foreign_key "metrics", "datasets"
  add_foreign_key "metrics", "organizations"
  add_foreign_key "query_executions", "datasets"
  add_foreign_key "query_executions", "organizations"
  add_foreign_key "query_executions", "reports", name: "fk_query_executions_report"
  add_foreign_key "query_executions", "users"
  add_foreign_key "reports", "datasets"
  add_foreign_key "reports", "datasets", column: ["dataset_id", "organization_id"], primary_key: ["id", "organization_id"], name: "fk_reports_dataset_same_org"
  add_foreign_key "reports", "organizations"
  add_foreign_key "reports", "users", column: "created_by_id"
  add_foreign_key "reports", "users", column: "updated_by_id"
  add_foreign_key "sessions", "users"
  add_foreign_key "sync_jobs", "data_sources"
  add_foreign_key "sync_jobs", "organizations"
end
