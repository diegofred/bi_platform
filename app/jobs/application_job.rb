class ApplicationJob < ActiveJob::Base
  # H-02 — correlation propagation (plan §21.3): a job spawned by a request
  # carries the request's correlation id through the serialized payload, so
  # request and job logs can be correlated; a job enqueued outside a
  # request (or re-run without one) gets a fresh id at deserialize time.
  def serialize
    super.merge("correlation_id" => Current.correlation_id)
  end

  def deserialize(job_data)
    super
    Current.correlation_id = job_data["correlation_id"].presence || SecureRandom.uuid
  end

  # Automatically retry jobs that encountered a deadlock
  # retry_on ActiveRecord::Deadlocked

  # Most jobs are safe to ignore if the underlying records are no longer available
  # discard_on ActiveJob::DeserializationError
end
