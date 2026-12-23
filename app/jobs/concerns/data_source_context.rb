# D-05 — Shared server-side re-validation for the data source jobs (T-02
# rule, plan §6.3): the organization is re-resolved from the explicit id the
# job was enqueued with, the source must belong to that organization, and the
# requesting user must still hold an active Admin/Owner membership. Any
# failed check makes the job a no-op — a job never trusts serialized state or
# client-sent identifiers.
module DataSourceContext
  extend ActiveSupport::Concern

  private

  # Returns [organization, data_source] or nil when access is no longer
  # valid. Sets Current.organization so policy role resolution works in the
  # job context.
  def authorized_source(organization_id, data_source_id, user_id)
    organization = TenantContext.resolve_organization!(organization_id)
    Current.organization = organization
    source = organization.data_sources.find_by(id: data_source_id)
    return if source.nil?

    user = User.find_by(id: user_id)
    return unless ApplicationPolicy.new(user, source).manage_resources?

    [ organization, source ]
  rescue ActiveRecord::RecordNotFound
    nil
  end

  # Error text persisted for the UI: redacted of credentials and connection
  # strings (D-07 sanitize) and bounded in size. The connectors raise safe
  # messages by contract (D-03); sanitize is the second line of defense.
  def safe_error_message(source, error)
    Connectors::ConnectionGuard
      .sanitize(error.message.to_s, secrets: (source.credentials || {}).values.map(&:to_s))
      .first(500)
  end

  def record_test_failure(source, error)
    Rails.logger.error("[TestDataSourceConnectionJob] source=#{source.id} failed: " \
                       "#{safe_error_message(source, error)}")
    source.update!(last_test_outcome: "failed", last_test_error: safe_error_message(source, error))
  end

  def record_discovery_failure(source, error)
    Rails.logger.error("[DiscoverDataSourceSchemaJob] source=#{source.id} failed: " \
                       "#{safe_error_message(source, error)}")
    source.update!(last_discovery_error: safe_error_message(source, error))
  end
end
