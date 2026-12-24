class DashboardsController < ApplicationController
  after_action :verify_authorized
  after_action :verify_policy_scoped, only: :index

  def index
    authorize Dashboard
    @dashboards = policy_scope(Current.organization.dashboards.order(:created_at))

    respond_to do |format|
      format.html
      format.json { render json: @dashboards }
    end
  end

  def show
    authorize dashboard
    @widgets = dashboard.dashboard_widgets.includes(:report).order(:position)

    respond_to do |format|
      format.html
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

    if assign_form_attributes(@dashboard) && @dashboard.save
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

    if assign_form_attributes(@dashboard) && @dashboard.save
      redirect_to dashboard_path(@dashboard), notice: "Dashboard updated."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    authorize dashboard
    @dashboard.destroy!
    redirect_to dashboards_path, notice: "Dashboard \"#{@dashboard.name}\" deleted."
  end

  # R-05 AC 3 — duplicate the dashboard with its layout, filters and
  # widgets (the model remaps the layout's widget ids to the copies' real
  # record ids).
  def duplicate
    authorize dashboard
    copy = dashboard.duplicate(created_by: Current.user)
    redirect_to dashboard_path(copy),
                notice: "Dashboard \"#{copy.name}\" created."
  end

  private

    def dashboard
      # Tenant-scoped lookup (T-02): a dashboard of another organization is 404.
      @dashboard ||= Current.organization.dashboards.find(params[:id])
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
      true
    rescue JSON::ParserError
      dashboard.errors.add(:base, "Layout must be valid JSON.")
      false
    end

    def dashboard_params
      params.require(:dashboard).permit(
        :name, :description, :visibility, :layout_json,
        dashboard_widgets_attributes: [ :id, :report_id, :position, :width, :height, :_destroy,
                                        { visualization_overrides: {} } ]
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
