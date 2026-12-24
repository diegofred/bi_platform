require "sidekiq/api"

module Sidekiq
  # H-02 — the per-job observability middleware: sets the correlation id for
  # jobs that reach Sidekiq outside the ActiveJob propagation (plain jobs),
  # emits the §21.2 queue-depth sample, times the job, and reports unhandled
  # job errors to the error tracker. ActiveJob jobs carry their correlation
  # id in the serialized payload (ApplicationJob#serialize); the middleware
  # reads it before perform so even the pre-perform work is correlated.
  class JobCorrelationMiddleware
    include Sidekiq::ServerMiddleware

    def call(job_instance, job_payload, queue)
      Current.correlation_id = correlation_id_from(job_payload)
      Observability::Metrics.record(
        "sidekiq.queue_depth", value: Sidekiq::Queue.new(queue).size, labels: { queue: queue }
      )
      started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
      yield
      Observability::Metrics.record(
        "sidekiq.job_duration_ms",
        value: ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started) * 1_000).round(2),
        labels: { queue: queue, job_class: job_class(job_payload) }
      )
    rescue Exception => error
      Observability::ErrorTracker.report(
        error,
        context: { correlation_id: Current.correlation_id, job_class: job_class(job_payload), queue: queue }
      )
      raise
    ensure
      Current.correlation_id = nil
    end

    private

    # ActiveJob jobs (the Sidekiq adapter wraps them) carry the correlation
    # id inside the serialized ActiveJob hash (args[0]); plain Sidekiq jobs
    # carry it at the payload top level. Anything else gets a fresh id.
    def correlation_id_from(job_payload)
      return job_payload["correlation_id"].presence if job_payload["correlation_id"].present?

      if job_payload["wrapped"].present? && job_payload.dig("args", 0).is_a?(Hash)
        return job_payload.dig("args", 0, "correlation_id").presence
      end

      SecureRandom.uuid
    end

    def job_class(job_payload)
      job_payload["wrapped"] || job_payload["class"] || "unknown"
    end
  end
end
