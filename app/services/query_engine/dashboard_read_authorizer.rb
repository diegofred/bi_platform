module QueryEngine
  # R-06 — the read-mode authorizer for dashboard widgets (plan §6.2
  # "Viewer reads shared dashboards", §28 step 12, §18.6 "permissions are
  # respected on each widget"): viewing the dashboard is the act that
  # grants the widget queries' dataset access, so a member without a
  # dataset surface (a Viewer) still sees the shared widgets' results —
  # exactly the stored definitions the dashboard's authors placed, with the
  # Q-04 limits and per-run authorization unchanged.
  #
  # DatasetPolicy itself is untouched: the report run path and the Q-06
  # endpoint keep their Analyst+ gate. This authorizer exists only for the
  # dashboard read mode and grants nothing beyond the widgets of a
  # dashboard the user can view right now — DashboardPolicy#show? is
  # re-resolved server-side on every check (T-02 rule: never from
  # client-sent identifiers), so a visibility change takes effect
  # immediately.
  class DashboardReadAuthorizer
    def initialize(user, dashboard)
      @user = user
      @dashboard = dashboard
    end

    def dataset_authorized?(dataset)
      dataset.organization_id == @dashboard.organization_id &&
        DashboardPolicy.new(@user, @dashboard).show?
    end

    # Field-level query permissions do not exist yet (the same default the
    # Q-04 PolicyAuthorizer carries; R-07 revisits this when global filters
    # land).
    def field_authorized?(_field) = true
  end
end
