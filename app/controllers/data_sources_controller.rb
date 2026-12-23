class DataSourcesController < ApplicationController
  before_action :set_data_source, only: %i[ show edit update destroy test_connection discover_schema ]

  after_action :verify_authorized
  after_action :verify_policy_scoped, only: :index

  def index
    authorize DataSource
    @data_sources = policy_scope(Current.organization.data_sources.order(:created_at))

    respond_to do |format|
      format.html
      format.json { render json: @data_sources }
    end
  end

  def show
    authorize @data_source

    respond_to do |format|
      format.html
      format.json { render json: @data_source }
    end
  end

  def new
    authorize DataSource
    @data_source = Current.organization.data_sources.new
  end

  def create
    authorize DataSource
    @data_source = Current.organization.data_sources.new

    if assign_form_attributes(@data_source) && @data_source.save
      redirect_to data_source_path(@data_source),
                  notice: "Data source \"#{@data_source.name}\" created."
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    authorize @data_source
  end

  def update
    authorize @data_source

    if assign_form_attributes(@data_source) && @data_source.save
      redirect_to data_source_path(@data_source), notice: "Data source updated."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    authorize @data_source
    @data_source.destroy!
    redirect_to data_sources_path, notice: "Data source \"#{@data_source.name}\" deleted."
  end

  # D-05 — Both operations run asynchronously (plan §9.3 jobs); the request
  # returns immediately and the outcome is shown on the source page once the
  # job records it. The job re-validates tenant access server-side (T-02).
  def test_connection
    authorize @data_source
    TestDataSourceConnectionJob.perform_later(Current.organization.id, @data_source.id, Current.user.id)
    redirect_to data_source_path(@data_source), notice: "Connection test started."
  end

  def discover_schema
    authorize @data_source
    DiscoverDataSourceSchemaJob.perform_later(Current.organization.id, @data_source.id, Current.user.id)
    redirect_to data_source_path(@data_source), notice: "Schema discovery started."
  end

  private

    def set_data_source
      # Tenant-scoped lookup: a source of another organization is 404.
      @data_source = Current.organization.data_sources.find(params[:id])
    end

    # Accepts either a structured JSON payload (configuration/credentials as
    # nested objects) or the HTML form's JSON textareas (*_json). Parse
    # failures are recorded on the model so the form re-renders with a safe
    # error (§15.2). Credentials are write-only: a blank field keeps the
    # stored secret, and organization_id is never permitted (tenant comes
    # from Current, plan §6.3).
    def assign_form_attributes(source)
      form = params.require(:data_source).permit(
        :name, :adapter_type, :configuration_json, :credentials_json,
        configuration: {}, credentials: {}
      ).to_h

      source.name = form["name"] if form["name"]
      source.adapter_type = form["adapter_type"] if form["adapter_type"].present?
      source.configuration = form["configuration"] if form["configuration"].is_a?(Hash)
      source.credentials = form["credentials"] if form["credentials"].is_a?(Hash)

      source.configuration = JSON.parse(form["configuration_json"]) if form["configuration_json"].present?
      source.credentials = JSON.parse(form["credentials_json"]) if form["credentials_json"].present?
      true
    rescue JSON::ParserError
      source.errors.add(:base, "Configuration and credentials must be valid JSON.")
      false
    end
end
