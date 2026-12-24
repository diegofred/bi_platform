# S-04 — Scheduled refresh of a dataset's analytics table (recorded default:
# scheduled refresh when refresh_interval is set). The job is
# self-rescheduling: after each pass it re-enqueues itself one interval out,
# so no extra scheduler gem is needed. next_refresh_at makes the chain
# self-correcting — a job that fires early (duplicate enqueue, clock skew)
# re-enqueues at the pending timestamp instead of materializing twice, and a
# failed refresh re-anchors the chain so one failure does not stop the
# schedule (the failure is recorded as a failed materialization event).
class RefreshDatasetJob < ApplicationJob
  queue_as :default

  def perform(organization_id, dataset_id)
    organization = TenantContext.resolve_organization!(organization_id)
    Current.organization = organization
    dataset = organization.datasets.find_by(id: dataset_id)
    return if dataset.nil? || dataset.refresh_interval.blank?

    interval = dataset.refresh_interval.minutes
    now = Time.current
    pending_at = dataset.next_refresh_at
    if pending_at.present? && pending_at > now
      RefreshDatasetJob.set(wait: pending_at - now).perform_later(organization_id, dataset_id)
      return
    end

    begin
      DataModeling::DatasetBuilder.new(dataset).materialize!
    rescue DataModeling::DatasetBuilder::BuildError => e
      Rails.logger.error("[RefreshDatasetJob] dataset=#{dataset_id} failed: #{e.message}")
    ensure
      dataset.update!(next_refresh_at: interval.from_now)
      RefreshDatasetJob.set(wait: interval).perform_later(organization_id, dataset.id)
    end
  rescue ActiveRecord::RecordNotFound
    nil
  end
end
