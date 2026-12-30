class DashboardsController < ApplicationController
  after_action :verify_authorized
  after_action :verify_policy_scoped, only: :index

  # R-06 — the builder's no-JavaScript round trips (the same progressive
  # enhancement pattern as the R-02 report builder): every builder button
  # submits the form, the controller persists the submitted state, applies
  # the operation to the saved dashboard and re-renders the builder. The
  # Stimulus dashboard_builder_controller is the drag/resize enhancement of
  # the same form. The value may carry a target ("move_up:12",
  # "remove_filter:region").
  BUILDER_OPERATIONS = %w[add_widget move_up move_down add_filter remove_filter].freeze

  def index
    authorize Dashboard
    @dashboards = policy_scope(Current.organization.dashboards.order(:created_at))

    respond_to do |format|
      format.html
      format.json { render json: @dashboards }
    end
  end

  # R-06 — the read mode: each widget renders through its report's query
  # path with per-widget permission checks (widget_state), positioned by
  # the stored §13.2 layout. R-07 — the submitted global filter values are
  # resolved against the stored §13.3 declarations first; each widget's
  # effective definition merges only the filters explicitly mapped to it.
  def show
    authorize dashboard
    @widgets = dashboard.dashboard_widgets.includes(:report).order(:position, :id)
    @applied_filters = dashboard.applied_filters(submitted_filter_values)

    respond_to do |format|
      format.html do
        @widget_states = @widgets.map { |widget| [ widget, widget_state(widget) ] }
        render :show
      end
      format.json { render json: dashboard_json }
    end
  end

  def new
    authorize Dashboard
    @dashboard = Current.organization.dashboards.new
    @reports = organization_reports
  end

  def create
    authorize Dashboard
    @dashboard = Current.organization.dashboards.new
    @dashboard.created_by = Current.user
    @dashboard.updated_by = Current.user
    @reports = organization_reports

    if assign_form_attributes(@dashboard) && save_with_derived_layout(@dashboard)
      record_audit("dashboard.created", @dashboard, name: @dashboard.name, visibility: @dashboard.visibility)
      redirect_to dashboard_path(@dashboard),
                  notice: "Dashboard \"#{@dashboard.name}\" created."
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    authorize dashboard
    @reports = organization_reports
  end

  def update
    authorize dashboard
    @dashboard.updated_by = Current.user
    @reports = organization_reports

    return apply_builder_operation if builder_operation?

    if assign_form_attributes(@dashboard) && save_with_derived_layout(@dashboard)
      record_audit("dashboard.updated", @dashboard, name: @dashboard.name, visibility: @dashboard.visibility)
      redirect_to dashboard_path(@dashboard), notice: "Dashboard updated."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    authorize dashboard
    @dashboard.destroy!
    record_audit("dashboard.deleted", @dashboard, name: @dashboard.name)
    redirect_to dashboards_path, notice: "Dashboard \"#{@dashboard.name}\" deleted."
  end

  # R-05 AC 3 — duplicate the dashboard with its layout, filters and
  # widgets (the model remaps the layout's widget ids to the copies' real
  # record ids).
  def duplicate
    authorize dashboard
    copy = dashboard.duplicate(created_by: Current.user)
    record_audit("dashboard.duplicated", copy, name: copy.name, source_dashboard_id: dashboard.id)
    redirect_to dashboard_path(copy),
                notice: "Dashboard \"#{copy.name}\" created."
  end

  private

    def dashboard
      # Tenant-scoped lookup (T-02): a dashboard of another organization is 404.
      @dashboard ||= Current.organization.dashboards.find(params[:id])
    end

    # -- R-06 builder round trips -------------------------------------------

    def builder_operation?
      BUILDER_OPERATIONS.include?(builder_operation)
    end

    def builder_operation
      params[:builder_op].to_s.partition(":").first
    end

    def builder_operation_target
      params[:builder_op].to_s.partition(":").last.to_i
    end

    # R-07 — the raw target string: filter ids are declared strings, not
    # widget record ids.
    def builder_operation_argument
      params[:builder_op].to_s.partition(":").last
    end

    # Every builder round trip first persists the submitted state (so field
    # edits survive the round trip), applies the operation to the saved
    # dashboard and redirects back to the builder. A failed save re-renders
    # the builder with the errors instead.
    def apply_builder_operation
      saved = assign_form_attributes(@dashboard) && save_with_derived_layout(@dashboard)
      return render :edit, status: :unprocessable_entity unless saved

      case builder_operation
      when "add_widget"
        return redirect_to edit_dashboard_path(@dashboard),
                           alert: "Choose a report to add as a widget." unless add_widget
      when "move_up" then move_widget(-1)
      when "move_down" then move_widget(1)
      when "add_filter" then add_filter
      when "remove_filter" then remove_filter
      end

      # The operation changed the widget rows after the save, so the stored
      # layout is re-derived from them — it must always reflect every
      # widget of the dashboard (the §13.2 identity rule). A rejected
      # derivation (a width beyond the grid) re-renders the builder with
      # the layout's stable error.
      return render :edit, status: :unprocessable_entity unless save_derived_layout(@dashboard)

      record_audit("dashboard.updated", @dashboard, name: @dashboard.name, builder_operation: builder_operation)
      redirect_to edit_dashboard_path(@dashboard)
    end

    def add_widget
      report = Current.organization.reports.find_by(id: params[:add_widget_report_id])
      return false if report.nil?

      @dashboard.dashboard_widgets.create!(
        report: report, position: next_widget_position
      )
      true
    end

    def move_widget(direction)
      widget = @dashboard.dashboard_widgets.find_by(id: builder_operation_target)
      return if widget.nil?

      ordered = @dashboard.dashboard_widgets.order(:position, :id).to_a
      index = ordered.index(widget)
      target = index + direction
      return if target.negative? || target >= ordered.size

      ordered[index], ordered[target] = ordered[target], ordered[index]
      ordered.each_with_index { |row, position| row.update!(position: position) }
    end

    def next_widget_position
      (@dashboard.dashboard_widgets.maximum(:position) || -1) + 1
    end

    # -- R-07 filter builder round trips -------------------------------------

    # Adds an empty but valid filter declaration (label "New filter"); the
    # builder form fills the label, type, operator and the per-widget
    # mappings. Removes the targeted filter by its declared id.
    def add_filter
      @dashboard.filters_configuration = {
        "filters" => filter_entries + [ { "id" => @dashboard.next_filter_id, "label" => "New filter",
                                          "operator" => "equals", "data_type" => "string",
                                          "mappings" => {} } ]
      }
      @dashboard.save!
    end

    def remove_filter
      @dashboard.filters_configuration = {
        "filters" => filter_entries.reject { |filter| filter["id"] == builder_operation_argument }
      }
      @dashboard.save!
    end

    def filter_entries
      entries = @dashboard.filters_configuration.is_a?(Hash) ? @dashboard.filters_configuration["filters"] : nil
      entries.is_a?(Array) ? entries : []
    end

    # -- R-06 layout derivation ----------------------------------------------

    # The builder form carries no layout JSON: the §13.2 layout is derived
    # server-side from the persisted widget rows (layout_from_widgets), so
    # it can never reference a widget that is not a real record (the §13.2
    # identity rule) and the R-05 layout validation still governs the
    # result. A client that submits layout_json explicitly (the R-05 API
    # path) keeps the exact R-05 behavior. The derivation runs in the same
    # transaction as the widget save, so a rejected layout rolls the whole
    # save back.
    def save_with_derived_layout(dashboard)
      dashboard.transaction do
        saved = dashboard.save
        if saved && derive_layout?(dashboard)
          saved = save_derived_layout(dashboard)
          raise ActiveRecord::Rollback unless saved
        end
        saved
      end
    end

    # Derives the §13.2 layout from the persisted widget rows and saves it
    # (the R-05 layout validation governs the result).
    def save_derived_layout(dashboard)
      dashboard.layout = dashboard.layout_from_widgets
      dashboard.save
    end

    def derive_layout?(dashboard)
      dashboard_params.key?("dashboard_widgets_attributes") && !dashboard_params.key?("layout_json")
    end

    # -- R-06 read mode ------------------------------------------------------

    # Per-widget permission checks and execution (AC 2/3): the widget's
    # report must still exist and be active (the R-05 AC 4 placeholder
    # otherwise), and the query runs through the Q-04 engine — re-validated
    # (Q-01), authorization re-checked per widget by the read authorizer
    # (viewing the dashboard is the grant), hard row cap and statement
    # timeout in force, so no unbounded query ever runs. A widget failure
    # renders its own safe state and never breaks the dashboard.
    def widget_state(widget)
      return { status: :unavailable } unless widget.report_available?

      applied_definition = dashboard.effective_definition_for(widget, @applied_filters)
      definition = applied_definition || widget.report.query_definition
      validation = QueryEngine::Validator.validate(definition, organization: Current.organization)
      unless validation.valid?
        return { status: :invalid,
                 message: applied_definition ? "the applied filters are not valid for this widget" :
                           "the report's stored query definition is no longer valid" }
      end

      result = QueryEngine::Executor.execute_definition(
        validation.definition, organization: Current.organization, user: Current.user,
        authorizer: QueryEngine::DashboardReadAuthorizer.new(Current.user, dashboard),
        report: widget.report
      )
      { status: :ok, result: result }
    # ResolutionError is the resolvers' stable failure (an empty or
    # unresolvable definition); ExecutionError the executor's. Both carry
    # safe, user-facing messages.
    rescue QueryEngine::ExecutionError, QueryEngine::ResolutionError => e
      { status: :error, message: e.message }
    end

    # R-07 — the read mode's submitted filter values (query params
    # filters[<filter id>]). Only declared filter ids and scalar values are
    # accepted; everything else is ignored. The values are data, never
    # code: the model coerces them to the filter's declared type and the
    # Q-01 engine re-validates the merged definition before anything runs.
    def submitted_filter_values
      raw = params[:filters]
      return {} unless raw.is_a?(ActionController::Parameters) || raw.is_a?(Hash)

      known_ids = dashboard.filter_definitions.index_by { |filter| filter[:id] }
      raw.to_unsafe_h.select do |key, value|
        known_ids.key?(key.to_s) && (value.is_a?(String) || value.is_a?(Numeric))
      end.transform_values(&:to_s)
    end

    # Strong params: organization_id is never permitted — the tenant comes
    # from Current (plan §6.3). The layout arrives as JSON (the R-06 builder
    # replaces the textarea) and is schema-validated by the model on save;
    # widget rows arrive as nested attributes and the model validates each
    # report against the dashboard's organization.
    def assign_form_attributes(dashboard)
      form = dashboard_params
      dashboard.name = form["name"] if form.key?("name")
      dashboard.description = form["description"] if form.key?("description")
      dashboard.visibility = form["visibility"] if form["visibility"].present?
      dashboard.dashboard_widgets_attributes = form["dashboard_widgets_attributes"] if form.key?("dashboard_widgets_attributes")
      if form.key?("layout_json")
        dashboard.layout = form["layout_json"].present? ? JSON.parse(form["layout_json"]) : {}
      end
      # R-07 — the builder's filter rows assemble the §13.3 declaration;
      # the model's save-time validation gates shape, operators and
      # type-compatible dimension mappings.
      dashboard.filters_configuration = build_filters_configuration(form["filters"]) if form.key?("filters")
      true
    rescue JSON::ParserError
      dashboard.errors.add(:base, "Layout must be valid JSON.")
      false
    end

    # R-07 — assembles filters_configuration from the builder form: one
    # entry per submitted filter id, with the per-widget mapping selects
    # (an empty select means "not mapped" and is dropped — an unmapped
    # widget is unaffected, plan §13.3). A widget submitted with _destroy=1
    # in the same request has its mapping dropped here, so removing a mapped
    # widget keeps the save valid (the stored declarations never reference a
    # widget the same save destroys) and the filter persists with the
    # surviving widgets' mappings.
    def build_filters_configuration(submitted)
      submitted = submitted.to_unsafe_h if submitted.respond_to?(:to_unsafe_h)
      return { "filters" => [] } unless submitted.is_a?(Hash)

      destroyed_widget_ids = destroyed_widget_ids_from_params
      filters = submitted.filter_map do |id, attrs|
        attrs = attrs.to_unsafe_h if attrs.respond_to?(:to_unsafe_h)
        next unless attrs.is_a?(Hash)

        mappings = attrs["mappings"].is_a?(Hash) ? attrs["mappings"] : {}
        mappings = mappings.transform_values { |value| value.to_s.presence }.compact
        mappings = mappings.except(*destroyed_widget_ids)
        { "id" => id.to_s, "label" => attrs["label"].to_s.strip, "operator" => attrs["operator"].to_s,
          "data_type" => attrs["data_type"].to_s, "mappings" => mappings }
      end
      { "filters" => filters }
    end

    def destroyed_widget_ids_from_params
      widgets = dashboard_params[:dashboard_widgets_attributes]
      return [] unless widgets.respond_to?(:each_value)

      widgets.each_value.select { |row| row.respond_to?(:[]) && row[:_destroy].to_s == "1" }
             .map { |row| row[:id] }.map(&:to_s)
    end

    def dashboard_params
      params.require(:dashboard).permit(
        :name, :description, :visibility, :layout_json,
        dashboard_widgets_attributes: [ :id, :report_id, :position, :width, :height, :_destroy,
                                        { visualization_overrides: {} } ],
        filters: {}
      )
    end

    def organization_reports
      Current.organization.reports.order(:name)
    end

    # Query output and layout only — no secrets can appear here (§15.2).
    def dashboard_json
      {
        id: dashboard.id,
        name: dashboard.name,
        description: dashboard.description,
        visibility: dashboard.visibility,
        layout: dashboard.layout,
        filters_configuration: dashboard.filters_configuration,
        widgets: @widgets.map do |widget|
          {
            id: widget.id,
            report_id: widget.report_id,
            report_available: widget.report_available?,
            position: widget.position,
            width: widget.width,
            height: widget.height,
            visualization_overrides: widget.visualization_overrides
          }
        end
      }
    end
end
