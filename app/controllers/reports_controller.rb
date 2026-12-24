class ReportsController < ApplicationController
  after_action :verify_authorized
  after_action :verify_policy_scoped, only: :index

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
  end

  def create
    authorize Report
    @report = Current.organization.reports.new
    @report.created_by = Current.user
    @report.updated_by = Current.user

    if assign_form_attributes(@report) && @report.save
      redirect_to report_path(@report), notice: "Report \"#{@report.name}\" created."
    else
      @datasets = organization_datasets
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    authorize report
    @datasets = organization_datasets
  end

  def update
    authorize report
    @report.updated_by = Current.user

    if assign_form_attributes(@report) && @report.save
      redirect_to report_path(@report), notice: "Report updated."
    else
      @datasets = organization_datasets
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
      format.json { render json: result_json(result) }
    end
  rescue QueryEngine::ExecutionError => e
    @run_error = e.message
    respond_to do |format|
      format.html { render :show, status: execution_status(e.code) }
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
    # organization by the model and the composite foreign key. The
    # definition arrives as form JSON (the R-02 builder replaces this
    # input) and is validated against the Q-01 engine metadata on save.
    def assign_form_attributes(report)
      form = params.require(:report).permit(
        :name, :description, :dataset_id, :visualization_type, :query_definition_json
      ).to_h

      report.name = form["name"] if form.key?("name")
      report.description = form["description"] if form.key?("description")
      report.dataset_id = form["dataset_id"] if form.key?("dataset_id")
      report.visualization_type = form["visualization_type"] if form["visualization_type"].present?
      if form.key?("query_definition_json")
        report.query_definition = form["query_definition_json"].present? ? JSON.parse(form["query_definition_json"]) : {}
      end
      true
    rescue JSON::ParserError
      report.errors.add(:base, "Query definition must be valid JSON.")
      false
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
        format.json do
          render json: { error: { code: "invalid_query", message: "the stored query definition is invalid",
                                  details: details } },
                 status: :unprocessable_entity
        end
      end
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
