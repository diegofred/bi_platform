class ReportsController < ApplicationController
  include QueryConcurrencyLimit
  after_action :verify_authorized
  after_action :verify_policy_scoped, only: :index

  # H-03 — the per-organization concurrency cap applies to the query
  # endpoint that executes a stored definition (AC 2); the other actions
  # are plain CRUD and stay uncapped.
  around_action :enforce_query_concurrency, only: :run

  # R-02 — the visual builder stages its state through ordinary form round
  # trips (progressive enhancement: every builder button works without
  # JavaScript; the Stimulus controller replaces the round trips with
  # client-side swaps and a live preview through the Q-06 endpoint). The
  # value may carry a row target ("remove_filter:2").
  BUILDER_OPERATIONS = %w[apply_dataset add_filter remove_filter add_sort remove_sort preview].freeze

  # R-02 — the builder views render the per-dataset field metadata (the
  # Stimulus controller swaps the offered fields client-side) and the field
  # options of the selected dataset (filter/sort selects).
  helper_method :builder_metadata, :builder_field_options

  def index
    authorize Report
    @reports = policy_scope(Current.organization.reports.order(:created_at))

    respond_to do |format|
      format.html
      format.json { render json: @reports }
    end
  end

  def show
    authorize report

    respond_to do |format|
      format.html
      format.json { render json: report }
    end
  end

  def new
    authorize Report
    @report = Current.organization.reports.new
    @datasets = organization_datasets
    @builder_state = builder_state_for(@report)
  end

  def create
    authorize Report
    @report = Current.organization.reports.new
    @report.created_by = Current.user
    @report.updated_by = Current.user
    @datasets = organization_datasets

    return render_builder_stage if builder_operation?

    if assign_form_attributes(@report) && @report.save
      redirect_to report_path(@report), notice: "Report \"#{@report.name}\" created."
    else
      @builder_state = builder_state_for(@report)
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    authorize report
    @datasets = organization_datasets
    @builder_state = builder_state_for(@report)
  end

  def update
    authorize report
    @report.updated_by = Current.user
    @datasets = organization_datasets

    return render_builder_stage if builder_operation?

    if assign_form_attributes(@report) && @report.save
      redirect_to report_path(@report), notice: "Report updated."
    else
      @builder_state = builder_state_for(@report)
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    authorize report
    @report.destroy!
    redirect_to reports_path, notice: "Report \"#{@report.name}\" deleted."
  end

  # R-01 AC 3 — run the stored definition through the Q-06 engine path: the
  # definition is re-validated (the dataset may have changed since the
  # report was saved), then executed by the Q-04 executor, which re-checks
  # authorization and records the execution with report_id. The report is
  # runnable independently of any dashboard (plan §12.3).
  def run
    authorize report, :run?

    validation = QueryEngine::Validator.validate(report.query_definition, organization: Current.organization)
    return render_invalid(validation) unless validation.valid?

    result = QueryEngine::Executor.execute_definition(
      validation.definition, organization: Current.organization, user: Current.user,
      authorizer: QueryEngine::PolicyAuthorizer.new(Current.user), report: report
    )
    @result = result

    respond_to do |format|
      format.html { render :show }
      format.turbo_stream { render_run_stream(notice: "Report ran — #{result.row_count} rows in #{result.duration_ms} ms.") }
      format.json { render json: result_json(result) }
    end
  rescue QueryEngine::ExecutionError => e
    @run_error = e.message
    respond_to do |format|
      format.html { render :show, status: execution_status(e.code) }
      format.turbo_stream { render_run_stream(alert: @run_error, status: execution_status(e.code)) }
      format.json do
        render json: { error: { code: e.code.to_s, message: e.message } },
               status: execution_status(e.code)
      end
    end
  end

  private

    def report
      # Tenant-scoped lookup (T-02): a report of another organization is 404.
      @report ||= Current.organization.reports.find(params[:id])
    end

    # Strong params: organization_id is never permitted — the tenant comes
    # from Current (plan §6.3); dataset_id is validated against the same
    # organization by the model and the composite foreign key. The builder
    # fields carry the staged visual-builder state; the assembled definition
    # is re-validated against the Q-01 engine metadata on save, so no SQL and
    # no unknown field ever reaches the engine. The JSON input remains the
    # API/advanced path (the HTML form no longer renders it — R-02).
    def assign_form_attributes(report)
      form = report_params
      report.name = form["name"] if form.key?("name")
      report.description = form["description"] if form.key?("description")
      report.dataset_id = form["dataset_id"] if form.key?("dataset_id")
      report.visualization_type = form["visualization_type"] if form["visualization_type"].present?
      # R-04 — the visualization options the builder form collects; the
      # model normalizes and validates them per type at save (AC 3).
      report.visualization_options = form["visualization_options"] if form.key?("visualization_options")
      if form["builder_form"] == "1"
        report.query_definition = assembled_definition(builder_state_from_params)
      elsif form.key?("query_definition_json")
        report.query_definition = form["query_definition_json"].present? ? JSON.parse(form["query_definition_json"]) : {}
      end
      true
    rescue JSON::ParserError
      report.errors.add(:base, "Query definition must be valid JSON.")
      false
    end

    def report_params
      params.require(:report).permit(
        :name, :description, :dataset_id, :visualization_type, :query_definition_json,
        :builder_form, :builder_limit, builder_dimensions: [], builder_metrics: [],
        builder_filters: [ :field, :operator, :value ], builder_sorts: [ :field, :direction ],
        visualization_options: [ :title, :legend, :x_axis_title, :y_axis_title ]
      )
    end

    # R-02 — builder staging: one round trip per builder button, re-rendering
    # the form with the staged state instead of saving. The definition is
    # assembled only from the selected dataset's own fields (AC 3) and the
    # preview runs the exact Q-06 engine path (validate → authorize →
    # execute), so its errors are the same safe, actionable messages.
    def builder_operation?
      BUILDER_OPERATIONS.include?(builder_operation)
    end

    def builder_operation
      params[:builder_op].to_s.partition(":").first
    end

    def builder_operation_target
      params[:builder_op].to_s.partition(":").last.to_i
    end

    def render_builder_stage
      assign_form_attributes(@report)
      @builder_state = apply_builder_operation(builder_state_from_params)
      run_builder_preview if builder_operation == "preview"
      render builder_template, status: :ok
    end

    def builder_template
      @report.persisted? ? :edit : :new
    end

    # The builder state the form renders from: the staged params during a
    # builder round trip, the report's own definition otherwise (initial
    # render and failed-save re-render).
    def builder_state_from_params
      form = report_params
      {
        dataset_id: form["dataset_id"],
        dimensions: Array(form["builder_dimensions"]),
        metrics: Array(form["builder_metrics"]),
        filters: indexed_builder_rows(form["builder_filters"]),
        sorts: indexed_builder_rows(form["builder_sorts"]),
        limit: form["builder_limit"]
      }
    end

    def builder_state_for(report)
      definition = report.query_definition.is_a?(Hash) ? report.query_definition.stringify_keys : {}
      {
        dataset_id: report.dataset_id,
        dimensions: Array(definition["dimensions"]),
        metrics: Array(definition["metrics"]),
        filters: definition["filters"].is_a?(Array) ? definition["filters"].map(&:stringify_keys) : [],
        sorts: definition["sort"].is_a?(Array) ? definition["sort"].map(&:stringify_keys) : [],
        limit: definition["limit"]
      }
    end

    # Rails groups multi-row inputs by name, so indexed names
    # (builder_filters[0][field]) arrive as a hash keyed by row index.
    def indexed_builder_rows(rows)
      return [] if rows.blank?

      rows.to_h.sort_by { |key, _| key.to_i }.map { |_, row| row }
    end

    def apply_builder_operation(state)
      case builder_operation
      when "apply_dataset"
        # The previously selected fields belong to another dataset; a fresh
        # pick keeps cross-dataset definitions impossible (AC 3).
        state[:dimensions] = []
        state[:metrics] = []
        state[:filters] = []
        state[:sorts] = []
      when "add_filter"
        state[:filters] << { "field" => "", "operator" => "equals", "value" => "" }
      when "remove_filter"
        state[:filters].delete_at(builder_operation_target)
      when "add_sort"
        state[:sorts] << { "field" => "", "direction" => "asc" }
      when "remove_sort"
        state[:sorts].delete_at(builder_operation_target)
      end
      state
    end

    # The Q-01 definition assembled from the staged builder state. Empty
    # rows (added but not filled in) are dropped; the validator re-checks
    # every field, operator and value type against the dataset metadata.
    def assembled_definition(state)
      dataset = Current.organization.datasets.find_by(id: state[:dataset_id])
      return {} unless dataset

      definition = {
        "dataset" => dataset.slug,
        "dimensions" => state[:dimensions],
        "metrics" => state[:metrics],
        "filters" => state[:filters].filter_map { |row| assembled_filter(dataset, row) },
        "sort" => state[:sorts].filter_map do |row|
          next if row["field"].blank?

          { "field" => row["field"], "direction" => row["direction"] }
        end
      }
      definition["limit"] = state[:limit].to_i if state[:limit].present?
      definition
    end

    def assembled_filter(dataset, row)
      return nil if row["field"].blank?

      filter = { "field" => row["field"], "operator" => row["operator"] }
      return filter if row["operator"].in?(QueryEngine::Validator::NULL_OPERATORS)

      filter["value"] = coerced_filter_value(dataset, row)
      filter
    end

    # Form values are strings; the validator expects typed values (a metric
    # filter compares numbers, list operators take arrays). The coercion is
    # data shaping only — the validator still type-checks the result and the
    # SQL builder binds it as a parameter (Q-03).
    def coerced_filter_value(dataset, row)
      list = row["operator"].in?(%w[in not_in between])
      values = list ? row["value"].to_s.split(",").map(&:strip) : [ row["value"].to_s ]
      values = values.map { |value| numeric_field?(dataset, row["field"]) ? numeric_value(value) : value }
      list ? values : values.first
    end

    def numeric_field?(dataset, field_name)
      dataset.metrics.active.exists?(name: field_name) ||
        dataset.dimensions.exists?(name: field_name, data_type: "number")
    end

    def numeric_value(value)
      case value
      when /\A-?\d+\z/ then Integer(value, 10)
      when /\A-?\d*\.\d+\z/ then Float(value)
      else value
      end
    end

    def run_builder_preview
      if @builder_state[:dataset_id].blank?
        return @preview_errors = [ "Select a dataset to preview." ]
      end

      validation = QueryEngine::Validator.validate(assembled_definition(@builder_state),
                                                   organization: Current.organization)
      return @preview_errors = validation.errors.map(&:message) unless validation.valid?

      @preview_result = QueryEngine::Executor.execute_definition(
        validation.definition, organization: Current.organization, user: Current.user,
        authorizer: QueryEngine::PolicyAuthorizer.new(Current.user)
      )
    rescue QueryEngine::ExecutionError => e
      @preview_error = e.message
    end

    # Per-dataset field metadata for the Stimulus controller: it swaps the
    # offered fields client-side when the dataset changes (AC 3) and builds
    # the live-preview definition for the Q-06 endpoint. Metadata only —
    # no query results and no secrets.
    def builder_metadata
      {
        datasets: @datasets.map do |dataset|
          {
            id: dataset.id,
            slug: dataset.slug,
            dimensions: dataset.dimensions.order(:name).map { |d| { name: d.name, data_type: d.data_type } },
            metrics: dataset.metrics.active.order(:name).map { |m| { name: m.name } }
          }
        end,
        operators: QueryEngine::Validator::OPERATORS
      }
    end

    # Every field the selected dataset offers: dimensions first, then active
    # metrics (the same namespace the Q-01 validator resolves).
    def builder_field_options(dataset)
      return [] unless dataset

      (dataset.dimensions.order(:name).map(&:name) +
        dataset.metrics.active.order(:name).map(&:name)).sort
    end

    def organization_datasets
      Current.organization.datasets.order(:name)
    end

    def render_invalid(validation)
      details = validation.errors.map { |issue| { code: issue.code.to_s, message: issue.message } }
      respond_to do |format|
        format.html do
          @run_error = "The stored query definition is no longer valid: " +
                       validation.errors.map(&:message).join("; ")
          render :show, status: :unprocessable_entity
        end
        format.turbo_stream do
          @run_error = "The stored query definition is no longer valid: " +
                       validation.errors.map(&:message).join("; ")
          render_run_stream(alert: @run_error, status: :unprocessable_entity)
        end
        format.json do
          render json: { error: { code: "invalid_query", message: "the stored query definition is invalid",
                                  details: details } },
                 status: :unprocessable_entity
        end
      end
    end

    # application-ui-experience: the run form is marked data-turbo-stream, so
    # the response replaces the results surface in place and confirms with a
    # toast; plain HTML submissions keep the full-page render (no-JS path).
    def render_run_stream(notice: nil, alert: nil, status: :ok)
      render turbo_stream: [
        turbo_stream.replace("report-results",
                             partial: "reports/results",
                             locals: { report: report, result: @result, run_error: @run_error }),
        turbo_stream.append("toasts", partial: "shared/ui/toast",
                                      locals: alert ? { kind: "alert", message: alert } : { kind: "notice", message: notice })
      ], status: status
    end

    def execution_status(code)
      case code
      when :dataset_not_authorized then :forbidden
      when :dataset_stale, :dataset_not_materialized then :conflict
      else :unprocessable_entity
      end
    end

    # The Q-04 normalized result plus the execution record's safe
    # attributes — query output only, no secrets can appear here (§15.2).
    def result_json(result)
      {
        report_id: report.id,
        columns: result.columns,
        rows: result.rows,
        row_count: result.row_count,
        truncated: result.truncated,
        duration_ms: result.duration_ms,
        cache_hit: result.execution.cache_hit,
        query_execution_id: result.execution.id
      }
    end
end
