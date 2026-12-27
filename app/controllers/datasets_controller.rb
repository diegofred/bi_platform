class DatasetsController < ApplicationController
  after_action :verify_authorized
  after_action :verify_policy_scoped, only: :index

  # application-ui-experience: the dataset detail's Turbo Frame sections.
  SECTIONS = %w[dimensions metrics relationships preview validation].freeze

  def index
    authorize Dataset
    @datasets = policy_scope(Current.organization.datasets.order(:created_at))

    respond_to do |format|
      format.html
      format.json { render json: @datasets }
    end
  end

  def show
    authorize dataset
    @schema_columns = schema_columns
    @section = params[:section].to_s.presence_in(SECTIONS) || "dimensions"

    # A Turbo Frame request for a non-default section returns only that
    # section's frame, so switching sections updates the page in place.
    if turbo_frame_request? && params[:section].to_s.presence_in(SECTIONS)
      render partial: "datasets/section", locals: { section: @section, lazy: false }
      return
    end

    respond_to do |format|
      format.html
      format.json { render json: dataset }
    end
  end

  # S-05 — sample rows from the materialized analytics table (JSON per §15;
  # HTML renders the show page with the preview panel filled in).
  def preview
    authorize dataset, :preview?
    @section = "preview"
    @preview = DataModeling::DatasetPreview.new(dataset, limit: preview_limit).call

    respond_to do |format|
      format.html { render :show }
      format.json { render json: @preview }
    end
  rescue DataModeling::DatasetPreview::PreviewError => e
    @preview_error = e.message
    respond_to do |format|
      format.html { render :show, status: :unprocessable_entity }
      format.json { render json: { error: e.message }, status: :unprocessable_entity }
    end
  end

  # S-05 — schema/field validation results over dimensions, metrics and
  # relationships (JSON per §15; HTML renders the show page's panel).
  def validate
    authorize dataset, :validate?
    @section = "validation"
    @validation = DataModeling::DatasetValidator.new(dataset).call

    respond_to do |format|
      format.html { render :show }
      format.json { render json: @validation }
    end
  end

  def new
    authorize Dataset
    @dataset = Current.organization.datasets.new
    @source_tables = organization_tables
  end

  def create
    authorize Dataset
    @dataset = Current.organization.datasets.new
    @dataset.created_by = Current.user

    if assign_form_attributes(@dataset) && @dataset.save
      enqueue_materialization(@dataset, on_create: true)
      record_audit("dataset.created", @dataset, name: @dataset.name, materialization_strategy: @dataset.materialization_strategy)
      redirect_to dataset_path(@dataset),
                  notice: "Dataset \"#{@dataset.name}\" created."
    else
      @source_tables = organization_tables
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    authorize dataset
    @source_tables = organization_tables
  end

  def update
    authorize dataset
    @dataset.created_by = Current.user

    if assign_form_attributes(@dataset) && @dataset.save
      enqueue_materialization(@dataset, on_create: false)
      record_audit("dataset.updated", @dataset, name: @dataset.name, materialization_strategy: @dataset.materialization_strategy)
      redirect_to dataset_path(@dataset), notice: "Dataset updated."
    else
      @source_tables = organization_tables
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    authorize dataset
    @dataset.destroy!
    record_audit("dataset.deleted", @dataset, name: @dataset.name)
    redirect_to datasets_path, notice: "Dataset \"#{@dataset.name}\" deleted."
  end

  private

    def dataset
      # Tenant-scoped lookup: a dataset of another organization is 404.
      @dataset ||= Current.organization.datasets.find(params[:id])
    end

    # The guided builder (S-05) submits the selected source tables as ids;
    # the advanced JSON path (definition_json) stays available for API
    # callers and takes effect only when no table ids were sent.
    # organization_id is never permitted — the tenant comes from Current
    # (plan §6.3); the model validates the ids against the organization's
    # own DataTables.
    def assign_form_attributes(dataset)
      form = params.require(:dataset).permit(
        :name, :description, :materialization_strategy, :refresh_interval, :definition_json,
        source_table_ids: []
      ).to_h

      dataset.name = form["name"] if form["name"]
      dataset.description = form["description"] if form.key?("description")
      dataset.materialization_strategy = form["materialization_strategy"] if form["materialization_strategy"].present?
      dataset.refresh_interval = form["refresh_interval"] if form.key?("refresh_interval")
      if form.key?("source_table_ids")
        ids = Array(form["source_table_ids"]).filter_map do |id|
          Integer(id) if id.to_s.match?(/\A\d+\z/)
        end.uniq
        dataset.definition = ids.empty? ? {} : { "source_tables" => ids }
      elsif form["definition_json"].present?
        dataset.definition = JSON.parse(form["definition_json"])
      end
      true
    rescue JSON::ParserError
      dataset.errors.add(:base, "Definition must be valid JSON.")
      false
    end

    # The schema fields the guided forms offer (dimension/metric field
    # selects): the current version's snapshot columns, deduplicated in
    # snapshot order.
    def schema_columns
      snapshot = dataset.dataset_versions.find_by(version: dataset.current_version)&.schema_snapshot
      Array(snapshot&.dig("tables")).flat_map { |table| Array(table["columns"]).map { |column| column["name"] } }
                                    .uniq
    end

    def preview_limit
      Integer(params[:limit])
    rescue ArgumentError, TypeError
      DataModeling::DatasetPreview::DEFAULT_LIMIT
    end

    # The org's discovered tables the guided builder offers (S-05); the
    # model validates the submitted ids against this same scope.
    def organization_tables
      DataTable.where(organization_id: Current.organization.id).includes(:data_source).order(:table_name)
    end

    # S-04 recorded default — materialized table on dataset save: a dataset
    # with the materialized_table strategy and source tables in its
    # definition is materialized on create and re-materialized after a
    # definition change by MaterializeDatasetJob. A definition without
    # source tables has nothing to materialize, and view datasets are
    # queried live.
    def enqueue_materialization(dataset, on_create:)
      return unless dataset.materialized_table?
      return if dataset.definition_source_table_ids.empty?
      return if !on_create && !dataset.saved_change_to_definition?

      MaterializeDatasetJob.perform_later(dataset.organization_id, dataset.id)
    end
end
