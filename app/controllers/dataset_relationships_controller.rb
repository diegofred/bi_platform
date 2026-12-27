# S-05 — Relationship management for the modeling UI (the S-03 model had no
# surface). Nested under a dataset (§15 route conventions): the dataset is
# always resolved through the current organization, so another
# organization's dataset (and with it its relationships) is 404.
# organization_id, dataset_id and status are never permitted — the tenant
# and the parent come from Current and the route, and a created relationship
# is active (deactivation is model-level history, not a UI concern in S-05).
class DatasetRelationshipsController < ApplicationController
  after_action :verify_authorized

  def create
    authorize DatasetRelationship
    @relationship = dataset.dataset_relationships.new(relationship_params)

    if @relationship.save
      redirect_to dataset_path(dataset, section: "relationships", anchor: "relationships"), notice: "Relationship added."
    else
      redirect_to dataset_path(dataset, section: "relationships", anchor: "relationships"),
                  alert: @relationship.errors.full_messages.to_sentence
    end
  end

  def destroy
    authorize relationship
    relationship.destroy!
    redirect_to dataset_path(dataset, section: "relationships", anchor: "relationships"), notice: "Relationship removed."
  end

  private

    def dataset
      # Tenant-scoped lookup: a dataset of another organization is 404.
      @dataset ||= Current.organization.datasets.find(params[:dataset_id])
    end

    def relationship
      @relationship ||= dataset.dataset_relationships.find(params[:id])
    end

    def relationship_params
      params.require(:dataset_relationship).permit(
        :related_dataset_id, :relationship_type, :cardinality, :source_key, :target_key
      )
    end
end
