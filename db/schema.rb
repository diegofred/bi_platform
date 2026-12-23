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

ActiveRecord::Schema[8.1].define(version: 2026_12_23_210000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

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

  create_table "organizations", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.jsonb "settings", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["slug"], name: "index_organizations_on_slug", unique: true
  end

  create_table "sessions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "ip_address"
    t.string "user_agent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "users", force: :cascade do |t|
    t.string "email_address", null: false
    t.string "password_digest", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email_address"], name: "index_users_on_email_address", unique: true
  end

  add_foreign_key "data_sources", "organizations"
  add_foreign_key "data_tables", "data_sources"
  add_foreign_key "data_tables", "organizations"
  add_foreign_key "memberships", "organizations"
  add_foreign_key "memberships", "users"
  add_foreign_key "sessions", "users"
end
