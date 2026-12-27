# S-02 — Semantic field management nested under a dataset (§15 route
# conventions): the dataset is always resolved through the current
# organization, so another organization's dataset (and with it its metrics)
# is 404. organization_id and dataset_id are never permitted — the tenant
# comes from Current and the parent from the route.
class MetricsController < ApplicationController
  after_action :verify_authorized

  def index
    authorize Metric
    @metrics = policy_scope(Metric.where(dataset: dataset).order(:name))

    respond_to do |format|
      format.html { redirect_to dataset_path(dataset, section: "metrics", anchor: "metrics") }
      format.json { render json: @metrics }
    end
  end

  def create
    authorize Metric
    @metric = dataset.metrics.new(metric_params)

    if @metric.save
      record_audit("metric.created", @metric, name: @metric.name, aggregation: @metric.aggregation, dataset_id: dataset.id)
      respond_to do |format|
        format.html { redirect_to dataset_path(dataset, section: "metrics", anchor: "metrics"), notice: "Metric added." }
        format.json { render json: @metric, status: :created }
      end
    else
      respond_to do |format|
        format.html { redirect_to dataset_path(dataset, section: "metrics", anchor: "metrics"), alert: @metric.errors.full_messages.to_sentence }
        format.json { render json: { errors: @metric.errors.full_messages }, status: :unprocessable_entity }
      end
    end
  end

  def update
    authorize metric

    if metric.update(metric_params)
      record_audit("metric.updated", metric, name: metric.name, aggregation: metric.aggregation, dataset_id: dataset.id)
      respond_to do |format|
        format.html { redirect_to dataset_path(dataset, section: "metrics", anchor: "metrics"), notice: "Metric updated." }
        format.json { render json: metric }
      end
    else
      respond_to do |format|
        format.html { redirect_to dataset_path(dataset, section: "metrics", anchor: "metrics"), alert: metric.errors.full_messages.to_sentence }
        format.json { render json: { errors: metric.errors.full_messages }, status: :unprocessable_entity }
      end
    end
  end

  def destroy
    authorize metric
    metric.destroy!
    record_audit("metric.deleted", metric, name: metric.name, dataset_id: dataset.id)
    redirect_to dataset_path(dataset, section: "metrics", anchor: "metrics"), notice: "Metric removed."
  end

  private

    def dataset
      # Tenant-scoped lookup: a dataset of another organization is 404.
      @dataset ||= Current.organization.datasets.find(params[:dataset_id])
    end

    def metric
      @metric ||= dataset.metrics.find(params[:id])
    end

    def metric_params
      params.require(:metric).permit(:name, :field_name, :aggregation, :expression, :format, :is_active)
    end
end
