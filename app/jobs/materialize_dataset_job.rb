# S-04 — Materializes a dataset's analytics table (recorded default:
# materialized table on dataset save). The organization is re-resolved
# server-side from the explicit id (T-02 rule) and the dataset must belong
# to it; anything else is a no-op. A failed materialization is recorded as a
# failed DatasetMaterialization event by the builder and only logged here —
# the previous analytics content is never touched.
class MaterializeDatasetJob < ApplicationJob
  queue_as :default

  def perform(organization_id, dataset_id)
    organization = TenantContext.resolve_organization!(organization_id)
    Current.organization = organization
    dataset = organization.datasets.find_by(id: dataset_id)
    return if dataset.nil? || !dataset.materialized_table?

    DataModeling::DatasetBuilder.new(dataset).materialize!
    schedule_refresh!(organization, dataset.reload)
  rescue ActiveRecord::RecordNotFound
    nil
  rescue DataModeling::DatasetBuilder::BuildError => e
    Rails.logger.error("[MaterializeDatasetJob] dataset=#{dataset_id} failed: #{e.message}")
  end

  private

    # Scheduled refresh (recorded default): a dataset with refresh_interval
    # re-materializes on that cadence. next_refresh_at is the dedup anchor —
    # when a refresh is already pending (a future timestamp), no second
    # chain is started; the pending RefreshDatasetJob self-corrects.
    def schedule_refresh!(organization, dataset)
      interval = dataset.refresh_interval
      return if interval.blank?

      now = Time.current
      return if dataset.next_refresh_at.present? && dataset.next_refresh_at > now

      wait = interval.minutes
      dataset.update!(next_refresh_at: wait.from_now)
      RefreshDatasetJob.set(wait: wait).perform_later(organization.id, dataset.id)
    end
end
