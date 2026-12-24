# R-05 — Dashboards (plan §7.4 dashboards, §13.2 layout) and their widgets
# (plan §7.4 dashboard_widgets). The layout JSONB stores the §13.2 grid
# shape (columns + per-widget x/y/width/height keyed by the widget's real
# record id); the DashboardWidget rows carry the report identity, the
# ordering and the per-widget size/override defaults.
#
# Tenant rule (plan §6.3): each widget row carries its own organization_id
# pinned to its dashboard's organization and to its report's organization
# by composite foreign keys, so a widget referencing another org's
# dashboard or report cannot exist even through a write that bypasses the
# model validations (T-04: "DB constraint where applicable").
class CreateDashboards < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  def change
    create_table :dashboards do |t|
      t.references :organization, null: false, foreign_key: true
      t.string :name, null: false
      t.text :description
      t.jsonb :layout, null: false, default: {}
      t.jsonb :filters_configuration, null: false, default: {}
      t.string :visibility, null: false, default: "members"
      # Plan §7.4 carries created_by_id/updated_by_id; both are nullable and
      # always set by the controller from the authenticated session — never
      # from client input.
      t.references :created_by, foreign_key: { to_table: :users }
      t.references :updated_by, foreign_key: { to_table: :users }
      t.timestamps

      t.index [ :organization_id, :name ], name: "index_dashboards_on_organization_id_and_name"
      # Composite foreign key target for the widgets' tenant pin.
      t.index [ :id, :organization_id ], unique: true,
                                         name: "index_dashboards_on_id_and_organization_id"
    end

    create_table :dashboard_widgets do |t|
      t.references :organization, null: false
      t.references :dashboard, null: false, foreign_key: true
      # Nullable: a deleted report nullifies the reference (the FK below)
      # and the widget survives to render a defined placeholder (R-05 AC 4,
      # plan §19.2 case 13) instead of the dashboard losing the widget.
      t.references :report, foreign_key: { to_table: :reports, on_delete: :nullify }
      t.integer :position, null: false, default: 0
      t.integer :width, null: false, default: 6
      t.integer :height, null: false, default: 4
      t.jsonb :visualization_overrides, null: false, default: {}
      t.timestamps

      t.index [ :dashboard_id, :position ], name: "index_dashboard_widgets_on_dashboard_id_and_position"
      t.index [ :id, :organization_id ], unique: true,
                                         name: "index_dashboard_widgets_on_id_and_organization_id"
    end

    # Composite FK target on the existing reports table (small; concurrent
    # creation keeps strong_migrations happy).
    add_index :reports, [ :id, :organization_id ], unique: true,
                                                   name: "index_reports_on_id_and_organization_id",
                                                   algorithm: :concurrently

    # The tenant pins: a widget's organization must be its dashboard's and
    # its report's organization. The tables were created empty in this
    # migration, so validation is instant (R-01's two-step pattern).
    add_foreign_key :dashboard_widgets, :dashboards,
                    column: [ :dashboard_id, :organization_id ],
                    primary_key: [ :id, :organization_id ],
                    name: "fk_dashboard_widgets_dashboard_same_org",
                    validate: false
    validate_foreign_key :dashboard_widgets, name: "fk_dashboard_widgets_dashboard_same_org"

    add_foreign_key :dashboard_widgets, :reports,
                    column: [ :report_id, :organization_id ],
                    primary_key: [ :id, :organization_id ],
                    name: "fk_dashboard_widgets_report_same_org",
                    validate: false
    validate_foreign_key :dashboard_widgets, name: "fk_dashboard_widgets_report_same_org"
  end
end
