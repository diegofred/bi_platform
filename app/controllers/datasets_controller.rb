class DatasetsController < ApplicationController
  after_action :verify_authorized
  after_action :verify_policy_scoped, only: :index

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

    respond_to do |format|
      format.html
      format.json { render json: dataset }
    end
  end

  def new
    authorize Dataset
    @dataset = Current.organization.datasets.new
  end

  def create
    authorize Dataset
    @dataset = Current.organization.datasets.new
    @dataset.created_by = Current.user

    if assign_form_attributes(@dataset) && @dataset.save
      redirect_to dataset_path(@dataset),
                  notice: "Dataset \"#{@dataset.name}\" created."
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
    authorize dataset
  end

  def update
    authorize dataset
    @dataset.created_by = Current.user

    if assign_form_attributes(@dataset) && @dataset.save
      redirect_to dataset_path(@dataset), notice: "Dataset updated."
    else
      render :edit, status: :unprocessable_entity
    end
  end

  def destroy
    authorize dataset
    @dataset.destroy!
    redirect_to datasets_path, notice: "Dataset \"#{@dataset.name}\" deleted."
  end

  private

    def dataset
      # Tenant-scoped lookup: a dataset of another organization is 404.
      @dataset ||= Current.organization.datasets.find(params[:id])
    end

    # The definition arrives as a JSON textarea (the advanced editor; S-05
    # replaces it with the guided builder). Parse failures are recorded on
    # the model so the form re-renders with a safe error (§15.2).
    # organization_id is never permitted — the tenant comes from Current
    # (plan §6.3).
    def assign_form_attributes(dataset)
      form = params.require(:dataset).permit(
        :name, :description, :materialization_strategy, :refresh_interval, :definition_json
      ).to_h

      dataset.name = form["name"] if form["name"]
      dataset.description = form["description"] if form.key?("description")
      dataset.materialization_strategy = form["materialization_strategy"] if form["materialization_strategy"].present?
      dataset.refresh_interval = form["refresh_interval"] if form.key?("refresh_interval")
      dataset.definition = JSON.parse(form["definition_json"]) if form["definition_json"].present?
      true
    rescue JSON::ParserError
      dataset.errors.add(:base, "Definition must be valid JSON.")
      false
    end
end
