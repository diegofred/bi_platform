# S-02 — Semantic field management nested under a dataset (§15 route
# conventions): the dataset is always resolved through the current
# organization, so another organization's dataset (and with it its
# dimensions) is 404. organization_id and dataset_id are never permitted —
# the tenant comes from Current and the parent from the route.
class DimensionsController < ApplicationController
  after_action :verify_authorized

  def index
    authorize Dimension
    @dimensions = policy_scope(Dimension.where(dataset: dataset).order(:position, :name))

    respond_to do |format|
      format.html { redirect_to dataset_path(dataset, section: "dimensions", anchor: "dimensions") }
      format.json { render json: @dimensions }
    end
  end

  def create
    authorize Dimension
    @dimension = dataset.dimensions.new(dimension_params)

    if @dimension.save
      respond_to do |format|
        format.html { redirect_to dataset_path(dataset, section: "dimensions", anchor: "dimensions"), notice: "Dimension added." }
        format.json { render json: @dimension, status: :created }
      end
    else
      respond_to do |format|
        format.html { redirect_to dataset_path(dataset, section: "dimensions", anchor: "dimensions"), alert: @dimension.errors.full_messages.to_sentence }
        format.json { render json: { errors: @dimension.errors.full_messages }, status: :unprocessable_entity }
      end
    end
  end

  def update
    authorize dimension

    if dimension.update(dimension_params)
      respond_to do |format|
        format.html { redirect_to dataset_path(dataset, section: "dimensions", anchor: "dimensions"), notice: "Dimension updated." }
        format.json { render json: dimension }
      end
    else
      respond_to do |format|
        format.html { redirect_to dataset_path(dataset, section: "dimensions", anchor: "dimensions"), alert: dimension.errors.full_messages.to_sentence }
        format.json { render json: { errors: dimension.errors.full_messages }, status: :unprocessable_entity }
      end
    end
  end

  def destroy
    authorize dimension
    dimension.destroy!
    redirect_to dataset_path(dataset, section: "dimensions", anchor: "dimensions"), notice: "Dimension removed."
  end

  private

    def dataset
      # Tenant-scoped lookup: a dataset of another organization is 404.
      @dataset ||= Current.organization.datasets.find(params[:dataset_id])
    end

    def dimension
      @dimension ||= dataset.dimensions.find(params[:id])
    end

    def dimension_params
      params.require(:dimension).permit(
        :name, :field_name, :data_type, :filterable, :groupable, :display_format, :position
      )
    end
end
